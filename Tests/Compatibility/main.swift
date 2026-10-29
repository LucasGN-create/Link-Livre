import AppKit
import Combine
import Foundation

let fm = FileManager.default
let project = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
let root = project.appendingPathComponent("Tests/Compatibility", isDirectory: true)
let fixtures = root.appendingPathComponent("fixtures", isDirectory: true)
let resources = project.appendingPathComponent("Resources", isDirectory: true)
let tools = resources.appendingPathComponent("tools", isDirectory: true)
let out = root.appendingPathComponent("out", isDirectory: true)
var checks: [[String: Any]] = []
var cases: [[String: Any]] = []

func check(_ condition: Bool, _ message: String) {
    checks.append(["check": message, "passed": condition])
    print("\(condition ? "PASS" : "FAIL"): \(message)")
    fflush(stdout)
}

@discardableResult
func wait(_ seconds: TimeInterval = 60, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

func run(_ executable: URL, _ arguments: [String]) throws -> (Int32, Data) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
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

func frameHashes(_ file: URL) throws -> [String] {
    let result = try run(tools.appendingPathComponent("ffmpeg"), ["-hide_banner", "-loglevel", "error", "-nostdin", "-threads", "1", "-i", file.path, "-map", "0:v:0", "-threads", "1", "-f", "framemd5", "-"])
    check(result.0 == 0, "source-resolution frames decode: \(file.lastPathComponent)")
    return String(decoding: result.1, as: UTF8.self).components(separatedBy: .newlines)
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        .compactMap { $0.split(separator: ",").last?.trimmingCharacters(in: .whitespaces) }
}

func newManager(_ name: String, overriddenResources: URL? = nil) -> DownloadManager {
    let state = out.appendingPathComponent(name + "-state", isDirectory: true)
    let destination = out.appendingPathComponent(name + "-downloads", isDirectory: true)
    try? fm.removeItem(at: state)
    try? fm.removeItem(at: destination)
    return DownloadManager(resources: overriddenResources ?? resources, storage: state, destination: destination, browser: SessionBrowser.none)
}

func awaitAll(_ manager: DownloadManager, name: String, seconds: TimeInterval = 90) {
    check(wait(seconds) { !manager.items.isEmpty && manager.items.allSatisfy { !$0.status.isActive } }, name + ": queue settles")
}

func nativePreview(_ file: URL) -> Bool {
    var result: Bool?
    DispatchQueue.global(qos: .userInitiated).async {
        let rendered = VideoCompatibility.hasNativePreview(file)
        DispatchQueue.main.async { result = rendered }
    }
    guard wait(20, until: { result != nil }) else { return false }
    return result == true
}

func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func conversionAttempts(_ wrappedResources: URL) -> [[String: Any]] {
    guard let data = try? String(contentsOf: wrappedResources.appendingPathComponent("transcode-attempts.jsonl"), encoding: .utf8) else { return [] }
    return data.split(separator: "\n").compactMap { line in
        guard let bytes = String(line).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
    }
}

func toolResources(_ name: String, ffmpegMode: String? = nil, unsupportedExtractor: Bool = false) throws -> (URL, URL) {
    let result = out.appendingPathComponent(name + "-resources", isDirectory: true)
    try? fm.removeItem(at: result)
    let wrappedTools = result.appendingPathComponent("tools", isDirectory: true)
    try fm.createDirectory(at: wrappedTools, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: wrappedTools.appendingPathComponent("deno"), withDestinationURL: tools.appendingPathComponent("deno"))
    let attempts = result.appendingPathComponent("transcode-attempts.jsonl")
    if ffmpegMode == "native-fail-hardware" {
        let python = """
        #!/usr/bin/python3
        import json, pathlib, subprocess, sys
        args = sys.argv[1:]
        attempts = pathlib.Path(\(String(reflecting: attempts.path)))
        result = subprocess.run([\(String(reflecting: tools.appendingPathComponent("ffprobe").path))] + args, capture_output=True)
        last = json.loads(attempts.read_text().splitlines()[-1]) if attempts.exists() and attempts.read_text().strip() else {}
        if result.returncode == 0 and '.compatible-' in args[-1] and last.get('hardware'):
            info = json.loads(result.stdout)
            for stream in info.get('streams', []):
                if stream.get('codec_type') == 'video':
                    stream.update(codec_name='h264', codec_tag_string='avc1', pix_fmt='yuv420p')
                elif stream.get('codec_type') == 'audio':
                    stream.update(codec_name='aac')
            sys.stdout.write(json.dumps(info))
        else:
            sys.stdout.buffer.write(result.stdout)
            sys.stderr.buffer.write(result.stderr)
        sys.exit(result.returncode)
        """
        let executable = wrappedTools.appendingPathComponent("ffprobe")
        try Data((python + "\n").utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    } else {
        try fm.createSymbolicLink(at: wrappedTools.appendingPathComponent("ffprobe"), withDestinationURL: tools.appendingPathComponent("ffprobe"))
    }
    if unsupportedExtractor {
        let path = wrappedTools.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\necho 'ERROR: Unsupported URL' >&2\nexit 1\n".utf8).write(to: path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    } else {
        try fm.createSymbolicLink(at: wrappedTools.appendingPathComponent("yt-dlp"), withDestinationURL: tools.appendingPathComponent("yt-dlp"))
    }
    let marker = result.appendingPathComponent("conversion-started")
    if let mode = ffmpegMode {
        let python = """
        #!/usr/bin/python3
        import json, os, pathlib, shutil, signal, sys, time
        args = sys.argv[1:]
        marker = pathlib.Path(\(String(reflecting: marker.path)))
        attempts = pathlib.Path(\(String(reflecting: attempts.path)))
        mode = \(String(reflecting: mode))
        encoder = next((args[i+1] for i, value in enumerate(args[:-1]) if value in ['-c:v', '-c:v:0']), '')
        transcode = '-progress' in args and (encoder in ['libx264', 'libx265'] or 'videotoolbox' in encoder)
        hardware = 'videotoolbox' in encoder
        if transcode:
            source = args[args.index('-i')+1]
            number = len(attempts.read_text().splitlines()) + 1 if attempts.exists() else 1
            previous_ended = (marker.parent / ('conversion-ended-' + str(number - 1))).exists()
            with attempts.open('a') as log:
                log.write(json.dumps({'encoder': encoder, 'hardware': hardware, 'input': source, 'output': args[-1], 'number': number, 'previous_ended': previous_ended}) + '\\n')
            first = not marker.exists()
            if mode == 'block-each':
                def terminated(signum, frame):
                    time.sleep(0.2)
                    (marker.parent / ('conversion-ended-' + str(number))).write_text('ended')
                    sys.exit(128 + signum)
                signal.signal(signal.SIGTERM, terminated)
            marker.write_text('started')
            if mode == 'fail' or mode == 'fail-hardware' and hardware:
                print('Compatibility conversion fixture failed', file=sys.stderr, flush=True)
                sys.exit(41)
            if mode in ['corrupt-hardware', 'native-fail-hardware'] and hardware:
                shutil.copyfile(source, args[-1])
                print('out_time_us=1000000', flush=True)
                print('progress=end', flush=True)
                sys.exit(0)
            if mode == 'block' and first or mode == 'block-each':
                while True:
                    print('out_time_us=100000', flush=True)
                    print('progress=continue', flush=True)
                    time.sleep(0.1)
        os.execv(\(String(reflecting: tools.appendingPathComponent("ffmpeg").path)), [\(String(reflecting: tools.appendingPathComponent("ffmpeg").path))] + args)
        """
        let executable = wrappedTools.appendingPathComponent("ffmpeg")
        try Data((python + "\n").utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    } else {
        try fm.createSymbolicLink(at: wrappedTools.appendingPathComponent("ffmpeg"), withDestinationURL: tools.appendingPathComponent("ffmpeg"))
    }
    return (result, marker)
}

try fm.createDirectory(at: out, withIntermediateDirectories: true)
let portFile = out.appendingPathComponent("server-port.txt")
try? fm.removeItem(at: portFile)
let server = Process()
server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
server.arguments = [root.appendingPathComponent("server.py").path, portFile.path]
server.standardOutput = FileHandle.nullDevice
server.standardError = FileHandle.nullDevice
try server.run()
defer { if server.isRunning { server.terminate() } }
guard wait(10, until: { fm.fileExists(atPath: portFile.path) }),
      let port = try? String(contentsOf: portFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
    print("FAIL: compatibility loopback fixture server did not start"); exit(1)
}
let base = "http://127.0.0.1:\(port)"
let portrait = fixtures.appendingPathComponent("portrait-vp9-opus.mp4")
let originalPortrait = try probe(portrait)
let originalNativePreview = nativePreview(portrait)
check(originalPortrait.videoCodec == "vp9" && originalPortrait.audioCodec == "opus", "fixture reproduces unsupported VP9/Opus container")
check(originalPortrait.width == 1080 && originalPortrait.height == 1920 && abs((originalPortrait.fps ?? 0) - 8) < 0.01, "portrait fixture is native 1080×1920 at 8 fps")

func exercise(_ name: String, filename: String, overriddenResources: URL? = nil) throws -> URL? {
    let manager = newManager(name, overriddenResources: overriddenResources)
    defer { manager.shutdown() }
    check(manager.sessionBrowser == .none, name + ": browser session explicitly disabled")
    check(manager.enqueue(base + "/" + filename, mode: .video), name + ": enqueues real file URL")
    awaitAll(manager, name: name)
    guard let item = manager.items.first, item.status == .completed, let file = item.fileURL else {
        check(false, name + ": completed file exists; " + (manager.items.first?.detail ?? "missing"))
        return nil
    }
    check(fm.fileExists(atPath: file.path), name + ": saved output exists")
    let source = try probe(fixtures.appendingPathComponent(filename))
    let result = try probe(file)
    check(VideoCompatibility.outputMatches(result, source: source), name + ": visual dimensions, duration and audio survive finalization")
    check(result.displayWidth == source.displayWidth && result.displayHeight == source.displayHeight, name + ": portrait/display orientation unchanged")
    check(abs((result.fps ?? 0) - (source.fps ?? 0)) < 0.01, name + ": frame rate unchanged")
    let renders = nativePreview(file)
    check(renders, name + ": macOS actually renders the saved first frame")
    check(VideoCompatibility.conversionArguments(from: file, to: out.appendingPathComponent("unused.mp4"), info: result) == nil, name + ": saved output needs no further compatibility conversion")
    check((try? fm.contentsOfDirectory(atPath: manager.destination.path).contains { $0.hasPrefix(".linklivre-") }) == false, name + ": temporary job directory cleaned")
    cases.append(["name": name, "source": filename, "output": file.path, "video_codec": result.videoCodec, "audio_codec": result.audioCodec ?? "none", "width": result.width, "height": result.height, "fps": result.fps ?? 0, "native_preview": renders])
    return file
}

do {
    if let converted = try exercise("portrait-convert", filename: "portrait-vp9-opus.mp4") {
        let info = try probe(converted)
        check(info.videoCodec == "h264" && info.audioCodec == "aac", "portrait VP9 and Opus become H264/AAC for native Mac playback")
        check(info.width == 1080 && info.height == 1920, "conversion preserves actual 1080×1920 pixels")
    }
    if let rotated = try exercise("rotation-preserved", filename: "rotated-vp9-opus.mp4") {
        let info = try probe(rotated)
        check(info.displayWidth == 1920 && info.displayHeight == 1080, "rotated source retains visual 1920×1080 orientation after compatibility encoding")
    }
    if let copied = try exercise("native-passthrough", filename: "native-h264-aac.mp4") {
        let original = try frameHashes(fixtures.appendingPathComponent("native-h264-aac.mp4"))
        let saved = try frameHashes(copied)
        check(original.count == 8 && saved == original, "already-compatible H264 retains every exact decoded source frame")
    }
    if let retagged = try exercise("hevc-retag", filename: "native-hevc-hev1.mp4") {
        let info = try probe(retagged)
        check(info.videoCodec == "hevc", "HEVC retag keeps HEVC codec")
        check(try frameHashes(fixtures.appendingPathComponent("native-hevc-hev1.mp4")) == frameHashes(retagged), "HEVC hev1→hvc1 retag preserves every decoded source frame")
        let raw = try run(tools.appendingPathComponent("ffprobe"), ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_tag_string", "-of", "default=nw=1:nk=1", retagged.path])
        check(String(decoding: raw.1, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "hvc1", "native HEVC sample entry is hvc1")
    }

    // Native 8K/HDR policy is verified without a costly long encoder run.
    let uhdJSON: [String: Any] = ["streams": [["codec_type": "video", "codec_name": "vp9", "codec_tag_string": "vp09", "width": 7680, "height": 4320, "pix_fmt": "yuv420p", "avg_frame_rate": "60/1", "duration": "1"], ["codec_type": "audio", "codec_name": "opus"]], "format": ["duration": "1", "bit_rate": "24000000"]]
    let uhdInfo = try VideoPlaybackInfo.parse(JSONSerialization.data(withJSONObject: uhdJSON))
    let uhdArgs = VideoCompatibility.conversionArguments(from: out.appendingPathComponent("8k-source.mp4"), to: out.appendingPathComponent("8k-output.mp4"), info: uhdInfo) ?? []
    check(uhdArgs.contains("hevc_videotoolbox") && uhdArgs.contains("hvc1") && VideoCompatibility.usesHardwareEncoder(uhdArgs), "8K compatibility uses hardware HEVC/hvc1 rather than reducing resolution")
    let uhdSoftware = VideoCompatibility.conversionArguments(from: out.appendingPathComponent("8k-source.mp4"), to: out.appendingPathComponent("8k-output.mp4"), info: uhdInfo, engine: .software) ?? []
    check(uhdSoftware.contains("libx265") && !VideoCompatibility.usesHardwareEncoder(uhdSoftware), "8K fallback explicitly uses software HEVC")
    let portraitHardware = VideoCompatibility.conversionArguments(from: portrait, to: out.appendingPathComponent("portrait-hardware.mp4"), info: originalPortrait) ?? []
    let portraitSoftware = VideoCompatibility.conversionArguments(from: portrait, to: out.appendingPathComponent("portrait-software.mp4"), info: originalPortrait, engine: .software) ?? []
    check(portraitHardware.contains("h264_videotoolbox") && VideoCompatibility.usesHardwareEncoder(portraitHardware), "portrait conversion defaults to the hardware H264 encoder")
    check(portraitSoftware.contains("libx264") && !VideoCompatibility.usesHardwareEncoder(portraitSoftware), "portrait CPU fallback is an explicit separate encoder")
    check(!uhdArgs.contains("-vf") && !uhdArgs.contains("-s") && !uhdArgs.contains("-r") && !uhdArgs.joined(separator: " ").contains("scale="), "8K conversion never requests resize or frame-rate reduction")

    var hdrJSON = uhdJSON
    var hdrStreams = hdrJSON["streams"] as! [[String: Any]]
    hdrStreams[0]["width"] = 3840
    hdrStreams[0]["height"] = 2160
    hdrStreams[0]["pix_fmt"] = "yuv420p10le"
    hdrStreams[0]["color_transfer"] = "smpte2084"
    hdrStreams[0]["color_primaries"] = "bt2020"
    hdrStreams[0]["color_space"] = "bt2020nc"
    hdrJSON["streams"] = hdrStreams
    let hdrInfo = try VideoPlaybackInfo.parse(JSONSerialization.data(withJSONObject: hdrJSON))
    let hdrArgs = VideoCompatibility.conversionArguments(from: out.appendingPathComponent("hdr-source.mp4"), to: out.appendingPathComponent("hdr-output.mp4"), info: hdrInfo) ?? []
    check(hdrArgs.contains("hevc_videotoolbox") && (hdrArgs.contains("p010le") || hdrArgs.contains("yuv420p10le")), "HDR/10-bit source keeps a hardware 10-bit HEVC output instead of 8-bit H264")
    check(hdrArgs.contains("smpte2084") && hdrArgs.contains("bt2020"), "HDR source color characteristics are carried to the compatible encoding")

    let raw = newManager("file-preserves-original")
    check(raw.enqueue(base + "/portrait-vp9-opus.mp4", mode: .file), "file mode enqueues original video as a file")
    awaitAll(raw, name: "file mode")
    check(raw.items.first?.status == .completed, "file mode completes")
    check(raw.items.first?.fileURL.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: portrait)), "file mode preserves original VP9/Opus bytes exactly")
    raw.shutdown()

    let directTools = try toolResources("direct-fallback", unsupportedExtractor: true)
    if let direct = try exercise("direct-fallback", filename: "portrait-vp9-opus.mp4", overriddenResources: directTools.0) {
        check(try probe(direct).videoCodec == "h264", "direct video fallback also normalizes unsupported codec")
    }

    var fallbackModes = ["fail-hardware", "corrupt-hardware"]
    if !originalNativePreview { fallbackModes.append("native-fail-hardware") }
    for mode in fallbackModes {
        let fallbackTools = try toolResources(mode, ffmpegMode: mode)
        if let recovered = try exercise(mode, filename: "portrait-vp9-opus.mp4", overriddenResources: fallbackTools.0) {
            check(try probe(recovered).videoCodec == "h264", mode + ": fallback saves native H264")
        }
        let attempts = conversionAttempts(fallbackTools.0)
        check(attempts.count == 2, mode + ": hardware rejection triggers exactly one fallback, no retry loop")
        check(attempts.first?["hardware"] as? Bool == true && attempts.last?["hardware"] as? Bool == false, mode + ": attempt order is hardware then software")
    }

    let blocking = try toolResources("cancel-conversion", ffmpegMode: "block")
    let cancelled = newManager("cancel-conversion", overriddenResources: blocking.0)
    check(cancelled.enqueue(base + "/portrait-vp9-opus.mp4?job=first\n" + base + "/portrait-vp9-opus.mp4?job=second", mode: .video), "enqueue conversion cancellation and following queue item")
    check(wait(30) { fm.fileExists(atPath: blocking.1.path) && cancelled.items.contains { $0.status == .converting } }, "cancellable compatibility conversion starts")
    let cancelledFirst = cancelled.items.first { $0.source.hasSuffix("job=first") }
    if let first = cancelledFirst { cancelled.cancel(first.id) }
    awaitAll(cancelled, name: "conversion cancellation", seconds: 60)
    check(cancelled.items.first { $0.source.hasSuffix("job=first") }?.status == .cancelled, "cancel during conversion remains cancelled")
    let next = cancelled.items.first { $0.source.hasSuffix("job=second") }
    check(next?.status == .completed && next?.fileURL != nil, "queue continues with a native-compatible following item")
    if let file = next?.fileURL { check(nativePreview(file), "following file renders natively after previous cancellation") }
    check((try? fm.contentsOfDirectory(atPath: cancelled.destination.path).filter { $0.hasPrefix(".linklivre-") }.isEmpty) == true, "cancelled conversion leaves no scratch folders")
    let cancelledAttempts = conversionAttempts(blocking.0).filter { ($0["input"] as? String)?.contains(cancelledFirst?.id.uuidString ?? "missing-job") == true }
    check(cancelledAttempts.count == 1 && cancelledAttempts.first?["hardware"] as? Bool == true, "cancelled hardware conversion never restarts using the CPU")
    cancelled.shutdown()

    // Both actions happen before process-exit callbacks run on the main queue.
    // Cancellation must be a job token, independent of the mutable history row.
    let clearingTools = try toolResources("cancel-clear", ffmpegMode: "block-each")
    let clearing = newManager("cancel-clear", overriddenResources: clearingTools.0)
    check(clearing.enqueue(base + "/portrait-vp9-opus.mp4", mode: .video), "enqueue cancel then clear-history fixture")
    check(wait(30) { fm.fileExists(atPath: clearingTools.1.path) && clearing.items.contains { $0.status == .converting } }, "hardware conversion running before cancel and clear")
    if let first = clearing.items.first {
        clearing.cancel(first.id)
        clearing.removeFinished()
    }
    check(clearing.items.isEmpty, "clear removes cancelled row before converter exit is delivered")
    check(wait(10) { (try? fm.contentsOfDirectory(atPath: clearing.destination.path).isEmpty) == true }, "cancel then clear still finishes and removes scratch files")
    let clearedAttempts = conversionAttempts(clearingTools.0)
    check(clearedAttempts.count == 1 && clearedAttempts.first?["hardware"] as? Bool == true, "removing cancelled history never restarts conversion on the CPU")
    check(clearing.enqueue(base + "/native-h264-aac.mp4", mode: .video), "queue accepts a fresh job after cancel then clear")
    awaitAll(clearing, name: "queue after cancel and clear")
    check(clearing.items.first?.status == .completed, "fresh compatible video finishes after cancelled row was removed")
    clearing.shutdown()

    let retryingTools = try toolResources("cancel-retry", ffmpegMode: "block-each")
    let retrying = newManager("cancel-retry", overriddenResources: retryingTools.0)
    check(retrying.enqueue(base + "/portrait-vp9-opus.mp4", mode: .video), "enqueue cancel then immediate retry fixture")
    check(wait(30) { fm.fileExists(atPath: retryingTools.1.path) && retrying.items.contains { $0.status == .converting } }, "hardware conversion running before immediate retry")
    if let first = retrying.items.first {
        retrying.cancel(first.id)
        retrying.retry(first.id)
    }
    check(wait(30) { conversionAttempts(retryingTools.0).count >= 2 }, "explicit immediate retry eventually starts a fresh conversion")
    let retriedAttempts = conversionAttempts(retryingTools.0)
    check(retriedAttempts.count == 2 && retriedAttempts.allSatisfy { $0["hardware"] as? Bool == true }, "cancelled attempt never becomes a CPU fallback; explicit retry starts hardware")
    check(retriedAttempts.last?["previous_ended"] as? Bool == true, "retried hardware starts only after cancelled process has completed termination")
    if let current = retrying.items.first { retrying.cancel(current.id) }
    awaitAll(retrying, name: "cancel explicit retry", seconds: 15)
    check(retrying.items.first?.status == .cancelled, "explicit retried conversion can also be cancelled")
    check(wait(10) { (try? fm.contentsOfDirectory(atPath: retrying.destination.path).isEmpty) == true }, "cancel then retry cleans both attempts' partial output")
    check(conversionAttempts(retryingTools.0).count == 2, "cancelling retried hardware does not schedule an additional CPU attempt")
    retrying.shutdown()

    let failing = try toolResources("failed-conversion", ffmpegMode: "fail")
    let failedConversion = newManager("failed-conversion", overriddenResources: failing.0)
    check(failedConversion.enqueue(base + "/portrait-vp9-opus.mp4", mode: .video), "enqueue controlled conversion failure")
    awaitAll(failedConversion, name: "conversion failure")
    check(fm.fileExists(atPath: failing.1.path), "failure occurred inside compatibility conversion")
    check(failedConversion.items.first?.status == .failed && failedConversion.items.first?.fileURL == nil, "failed conversion never saves incompatible file as completed")
    check((try? fm.contentsOfDirectory(atPath: failedConversion.destination.path).isEmpty) == true, "failed conversion cleans partial output")
    let failedAttempts = conversionAttempts(failing.0)
    check(failedAttempts.count == 2 && failedAttempts.first?["hardware"] as? Bool == true && failedAttempts.last?["hardware"] as? Bool == false, "when both encoders fail the job stops after one hardware and one software attempt")
    failedConversion.shutdown()

    let closingTools = try toolResources("shutdown-conversion", ffmpegMode: "block")
    let closing = newManager("shutdown-conversion", overriddenResources: closingTools.0)
    check(closing.enqueue(base + "/portrait-vp9-opus.mp4?job=first\n" + base + "/native-h264-aac.mp4?job=second", mode: .video), "enqueue conversion shutdown fixture")
    check(wait(30) { fm.fileExists(atPath: closingTools.1.path) && closing.items.contains { $0.status == .converting } }, "conversion running before shutdown")
    closing.shutdown()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    check(closing.items.count == 2 && closing.items.allSatisfy { $0.status == .cancelled }, "shutdown cancels conversion and prevents queued job starting")
    check((try? fm.contentsOfDirectory(atPath: closing.destination.path).isEmpty) == true, "shutdown removes converter partial files")
    let closingAttempts = conversionAttempts(closingTools.0)
    check(closingAttempts.count == 1 && closingAttempts.first?["hardware"] as? Bool == true, "shutdown never starts the CPU fallback or another conversion")
} catch {
    check(false, "Unexpected compatibility test error: \(error)")
}

let failures = checks.filter { ($0["passed"] as? Bool) == false }.count
let report: [String: Any] = ["created_at": ISO8601DateFormatter().string(from: Date()), "passed": checks.count - failures, "failed": failures, "source_native_preview": originalNativePreview, "scope": "Local generated media on loopback; browser disabled. Native preview uses AVFoundation to decode a frame, not ffprobe metadata only.", "checks": checks, "cases": cases]
try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: out.appendingPathComponent("report.json"))
let log = checks.map { "\(($0["passed"] as? Bool) == true ? "PASS" : "FAIL"): \($0["check"] as? String ?? "")" }.joined(separator: "\n") + "\nCOMPATIBILITY RESULT: \(checks.count - failures) passed, \(failures) failed\n"
try Data(log.utf8).write(to: out.appendingPathComponent("report.log"))
print("COMPATIBILITY RESULT: \(checks.count - failures) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
