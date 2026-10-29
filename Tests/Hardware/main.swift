import Foundation

let project = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let output = project.deletingLastPathComponent().appendingPathComponent("work/hardware-conversion", isDirectory: true)
let tools = project.appendingPathComponent("Resources/tools", isDirectory: true)
let knownStory = project.deletingLastPathComponent().appendingPathComponent("work/story-repair/original-vp9.mp4")
let storyFile = FileManager.default.fileExists(atPath: knownStory.path) ? knownStory : output.appendingPathComponent("story-fixture.mp4")
var checks: [[String: Any]] = []
var previews: [String: Bool] = [:]

func check(_ result: Bool, _ message: String) {
    checks.append(["check": message, "passed": result])
    print("\(result ? "PASS" : "FAIL"): \(message)")
    fflush(stdout)
}

func run(_ executable: URL, _ arguments: [String]) throws -> (Int32, Data) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, data)
}

func probe(_ file: URL) throws -> VideoPlaybackInfo {
    let result = try run(tools.appendingPathComponent("ffprobe"), VideoCompatibility.probeArguments(for: file))
    check(result.0 == 0, "ffprobe reads \(file.lastPathComponent)")
    return try VideoPlaybackInfo.parse(result.1)
}

func audioHash(_ file: URL) throws -> Data {
    let result = try run(tools.appendingPathComponent("ffmpeg"), ["-hide_banner", "-loglevel", "error", "-i", file.path, "-map", "0:a:0", "-c:a", "copy", "-f", "hash", "-hash", "sha256", "-"])
    check(result.0 == 0, "compressed audio can be hashed: \(file.lastPathComponent)")
    return result.1
}

func flag(_ name: String, in args: [String]) -> String? {
    guard let index = args.firstIndex(of: name), args.indices.contains(index + 1) else { return nil }
    return args[index + 1]
}

if CommandLine.arguments.contains("--helper-convert") {
    var results: [[String: Any]] = []
    for (name, source) in [
        ("story", storyFile),
        ("4k", output.appendingPathComponent("4k-vp9.mp4")),
        ("8k", output.appendingPathComponent("8k-vp9.mp4")),
        ("hdr", output.appendingPathComponent("hdr-vp9.mp4")),
        ("static-hdr", output.appendingPathComponent("hdr-static-vp9.mkv"))
    ] {
        let info = try probe(source)
        let destination = output.appendingPathComponent("helper-" + name + ".mp4")
        guard let args = VideoCompatibility.conversionArguments(from: source, to: destination, info: info) else {
            check(false, "\(name): incompatible fixture must require conversion")
            exit(1)
        }
        check(VideoCompatibility.usesHardwareEncoder(args), "\(name): final app helper selects hardware")
        let started = Date()
        let result = try run(tools.appendingPathComponent("ffmpeg"), args)
        let elapsed = Date().timeIntervalSince(started)
        check(result.0 == 0, "\(name): actual app helper arguments execute successfully")
        var converted = try probe(destination)
        var fallback = false
        if name == "static-hdr" && !VideoCompatibility.outputMatches(converted, source: info) {
            check(!info.hdrParameters.isEmpty, "static HDR fixture has mastering display and content light metadata")
            let softwareArgs = VideoCompatibility.conversionArguments(from: source, to: destination, info: info, engine: .software) ?? []
            check(flag("-c:v", in: softwareArgs) == "libx265", "static HDR mismatch explicitly selects the CPU fallback")
            let softwareResult = try run(tools.appendingPathComponent("ffmpeg"), softwareArgs)
            check(softwareResult.0 == 0, "static HDR software fallback executes successfully")
            converted = try probe(destination)
            fallback = true
        }
        check(VideoCompatibility.outputMatches(converted, source: info), "\(name): actual app helper output retains source attributes")
        check(VideoCompatibility.hasNativePreview(destination), "\(name): app helper output has native preview")
        if info.hasAudio { check(try audioHash(source) == audioHash(destination), "\(name): app helper retains compressed source audio") }
        check(converted.videoCodec == (["8k", "hdr", "static-hdr"].contains(name) ? "hevc" : "h264"), "\(name): app helper chooses expected native video profile")
        if name == "static-hdr" {
            check(info.hdrParameters.count == 2, "real HDR fixture exposes both mastering display and content light metadata")
            var stripped = converted
            stripped.hdrParameters = []
            check(!VideoCompatibility.outputMatches(stripped, source: info), "missing HDR static metadata rejects a candidate and requires fallback")
            let softwareFile = output.appendingPathComponent("helper-static-hdr-software.mp4")
            let softwareArgs = VideoCompatibility.conversionArguments(from: source, to: softwareFile, info: info, engine: .software) ?? []
            check(flag("-c:v", in: softwareArgs) == "libx265", "HDR CPU fallback explicitly uses the high-quality HEVC encoder")
            let softwareResult = try run(tools.appendingPathComponent("ffmpeg"), softwareArgs)
            check(softwareResult.0 == 0, "real static HDR CPU fallback executes successfully")
            let softwareInfo = try probe(softwareFile)
            check(VideoCompatibility.outputMatches(softwareInfo, source: info), "real static HDR CPU fallback retains mastering display, content light, color and 10-bit pixels")
            check(VideoCompatibility.hasNativePreview(softwareFile), "static HDR CPU fallback has native preview")
        }
        results.append(["case": name, "command": args, "elapsed_seconds": elapsed, "exit_code": result.0, "output": destination.path, "hardware_required": flag("-allow_sw", in: args) == "0", "software_fallback_needed": fallback, "source_hdr_parameters": info.hdrParameters, "output_hdr_parameters": converted.hdrParameters])
    }
    let report: [String: Any] = ["cases": results, "checks": checks, "failed": checks.filter { $0["passed"] as? Bool == false }.count]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("helper-validation.json"))
    exit(checks.contains { $0["passed"] as? Bool == false } ? 1 : 0)
}

let story = storyFile
let storyInfo = try probe(story)
let target = output.appendingPathComponent("arguments-only.mp4")
let hardware = VideoCompatibility.conversionArguments(from: story, to: target, info: storyInfo) ?? []
let software = VideoCompatibility.conversionArguments(from: story, to: target, info: storyInfo, engine: .software) ?? []
check(flag("-c:v", in: hardware) == "h264_videotoolbox", "ordinary SDR conversion defaults to Mac hardware")
check(VideoCompatibility.usesHardwareEncoder(hardware), "hardware encoding is identified")
check(flag("-allow_sw", in: hardware) == "0", "hardware attempt prohibits silent CPU substitution")
check(flag("-q:v", in: hardware) == "80", "hardware selects high quality")
check(flag("-prio_speed", in: hardware) == "1" && flag("-power_efficient", in: hardware) == "0", "hardware requests performance without power-saving preference")
check(flag("-realtime", in: hardware) == "0", "conversion need not satisfy real-time capture constraints")
check(flag("-c:a", in: hardware) == "copy", "compatible source audio is copied")
check(flag("-fps_mode", in: hardware) == "passthrough", "frame timing is retained")
check(!hardware.contains("-s") && !hardware.contains("-r") && !hardware.contains("-vf"), "hardware conversion does not resize or force frame rate")
check(flag("-c:v", in: software) == "libx264" && !VideoCompatibility.usesHardwareEncoder(software), "CPU fallback is explicit")
check(flag("-threads", in: software) == "0", "H.264 CPU fallback can use available cores")

let originalAudio = try audioHash(story)
for name in ["story-hardware", "story-cpu"] {
    let file = output.appendingPathComponent(name + ".mp4")
    let converted = try probe(file)
    check(VideoCompatibility.outputMatches(converted, source: storyInfo), "\(name): resolution, timing, color and audio satisfy the compatibility validator")
    check(converted.videoCodec == "h264" && converted.videoTag == "avc1", "\(name): native H.264 MP4 output")
    check(try audioHash(file) == originalAudio, "\(name): compressed audio payload is unchanged")
    previews[name] = VideoCompatibility.hasNativePreview(file)
    check(previews[name] == true, "\(name): AVFoundation renders a native preview")
}

let bundledEightK = project.appendingPathComponent("Tests/UHD/fixtures/4320/source.mp4")
let eightKSource = FileManager.default.fileExists(atPath: bundledEightK.path) ? bundledEightK : output.appendingPathComponent("8k-native-source.mp4")
let eightK = try probe(eightKSource)
let eightKOutputFile = output.appendingPathComponent("8k-hardware.mp4")
let eightKOutput = try probe(eightKOutputFile)
check(eightKOutput.displayWidth == 7680 && eightKOutput.displayHeight == 4320, "real hardware HEVC output keeps native 8K dimensions")
check(eightKOutput.videoCodec == "hevc" && eightKOutput.videoTag == "hvc1", "8K output uses native HEVC tag")
check(VideoCompatibility.outputMatches(eightKOutput, source: eightK), "8K hardware output retains timing and audio")
check(try audioHash(eightKOutputFile) == audioHash(eightKSource), "8K hardware output preserves compressed audio payload")
previews["8k-hardware"] = VideoCompatibility.hasNativePreview(eightKOutputFile)
check(previews["8k-hardware"] == true, "8K hardware output has native AVFoundation preview")
check(VideoCompatibility.conversionArguments(from: eightKSource, to: target, info: eightK) == nil, "already-compatible native 8K files avoid conversion")

let bundledFourK = project.appendingPathComponent("Tests/UHD/fixtures/2160/source.mp4")
let fourKSource = FileManager.default.fileExists(atPath: bundledFourK.path) ? bundledFourK : output.appendingPathComponent("4k-native-source.mp4")
let fourK = try probe(fourKSource)
let fourKOutputFile = output.appendingPathComponent("4k-hardware.mp4")
let fourKOutput = try probe(fourKOutputFile)
check(fourKOutput.displayWidth == 3840 && fourKOutput.displayHeight == 2160, "real hardware H.264 output keeps native 4K dimensions")
check(VideoCompatibility.outputMatches(fourKOutput, source: fourK), "4K hardware output retains timing and audio")
check(try audioHash(fourKOutputFile) == audioHash(fourKSource), "4K hardware output preserves compressed audio payload")
previews["4k-hardware"] = VideoCompatibility.hasNativePreview(fourKOutputFile)
check(previews["4k-hardware"] == true, "4K hardware output has native AVFoundation preview")

let hdrFile = output.appendingPathComponent("hdr10-source.mp4")
let hdrSource = try probe(hdrFile)
let hdrOutputFile = output.appendingPathComponent("hdr-hardware.mp4")
let hdrOutput = try probe(hdrOutputFile)
check(hdrSource.isHDR && hdrSource.isHighBitDepth, "fixture represents PQ 10-bit HDR")
check(hdrOutput.isHDR && hdrOutput.isHighBitDepth, "hardware HEVC retains HDR and 10-bit pixels")
check(hdrOutput.colorPrimaries == "bt2020" && hdrOutput.colorTransfer == "smpte2084" && hdrOutput.colorSpace == "bt2020nc", "hardware HEVC retains BT.2020 PQ color metadata")
check(VideoCompatibility.outputMatches(hdrOutput, source: hdrSource), "HDR output satisfies compatibility validator")
previews["hdr-hardware"] = VideoCompatibility.hasNativePreview(hdrOutputFile)
check(previews["hdr-hardware"] == true, "10-bit HDR hardware output has native AVFoundation preview")

let summary: [String: Any] = ["checks": checks, "native_previews": previews, "passed": checks.filter { $0["passed"] as? Bool == true }.count, "failed": checks.filter { $0["passed"] as? Bool == false }.count]
try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("validation.json"))
exit(checks.contains { $0["passed"] as? Bool == false } ? 1 : 0)
