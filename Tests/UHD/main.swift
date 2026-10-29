import AppKit
import Combine
import Foundation

let fm = FileManager.default
let project = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
let root = project.appendingPathComponent("Tests/UHD", isDirectory: true)
let fixtures = root.appendingPathComponent("fixtures", isDirectory: true)
let out = root.appendingPathComponent("out", isDirectory: true)
let resources = project.appendingPathComponent("Resources", isDirectory: true)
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

func probe(_ file: URL) throws -> [[String: Any]] {
    let result = try run(resources.appendingPathComponent("tools/ffprobe"), ["-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height,nb_frames,bit_rate", "-of", "json", file.path])
    check(result.0 == 0, "ffprobe reads \(file.lastPathComponent)")
    return (try JSONSerialization.jsonObject(with: result.1) as? [String: Any])?["streams"] as? [[String: Any]] ?? []
}

func decodedFrameHashes(_ file: URL) throws -> [String] {
    let result = try run(resources.appendingPathComponent("tools/ffmpeg"), ["-hide_banner", "-loglevel", "error", "-nostdin", "-threads", "1", "-i", file.path, "-map", "0:v:0", "-threads", "1", "-f", "framemd5", "-"])
    check(result.0 == 0, "decode source-resolution frames of \(file.lastPathComponent)")
    return String(decoding: result.1, as: UTF8.self).components(separatedBy: .newlines)
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        .compactMap { $0.split(separator: ",").last?.trimmingCharacters(in: .whitespaces) }
}

try fm.createDirectory(at: out, withIntermediateDirectories: true)
let portFile = root.appendingPathComponent("server-port.txt")
let suppliedBase = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
var ownedServer: Process?
let base: String
if !suppliedBase.isEmpty {
    base = suppliedBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
} else {
    try? fm.removeItem(at: portFile)
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = [root.appendingPathComponent("server.py").path, portFile.path]
    server.standardOutput = FileHandle.nullDevice
    server.standardError = FileHandle.nullDevice
    try server.run()
    ownedServer = server
    guard wait(10, until: { fm.fileExists(atPath: portFile.path) }),
          let port = try? String(contentsOf: portFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
        print("FAIL: UHD fixture server could not start"); exit(1)
    }
    base = "http://127.0.0.1:\(port)"
}
defer { if let server = ownedServer, server.isRunning { server.terminate() } }

func exercise(_ name: String, master: String, expectedHeight: Int, qualityHeight: Int? = nil) throws {
    let state = out.appendingPathComponent(name + "-state", isDirectory: true)
    let destination = out.appendingPathComponent(name + "-downloads", isDirectory: true)
    try? fm.removeItem(at: state)
    try? fm.removeItem(at: destination)
    let manager = DownloadManager(resources: resources, storage: state, destination: destination, browser: SessionBrowser.none)
    defer { manager.shutdown() }
    check(manager.sessionBrowser == .none, name + ": anonymous mode is explicit")
    check(manager.engineReady, name + ": all bundled tools present")
    let source = base + "/" + master
    manager.inspect(source, mode: .video)
    check(wait { !manager.isInspecting }, name + ": actual metadata probe finishes")
    guard let preview = manager.preview else {
        check(false, name + ": actual metadata preview available; " + (manager.previewError ?? "no error"))
        return
    }
    let options = manager.qualityOptions(for: .video)
    let tiers = options.dropFirst().compactMap(\.height)
    let expectedTiers = master == "master.m3u8" ? [4320, 2160, 1080] : [2160, 1080]
    check(tiers == expectedTiers, name + ": all native tiers sorted descending \(tiers)")
    let maxHeight = master == "master.m3u8" ? 4320 : 2160
    check(options.first?.id == "best" && options.first?.height == maxHeight, name + ": default is maximum native source \(maxHeight)p")
    check(manager.selectedQualityID == "best", name + ": paste resets selection to maximum")
    let expectedMaxRate: Double = maxHeight == 4320 ? 24000 : 8000
    check(abs((options.first?.bitrateKbps ?? 0) - expectedMaxRate) < 0.01, name + ": estimated bitrate comes from master manifest \(expectedMaxRate) kb/s")
    check(options.first?.detail?.contains("×") == true && options.first?.detail?.contains("Mb/s") == true, name + ": default exposes resolution and available source bitrate")
    var qualityID = "best"
    if let qualityHeight {
        guard let choice = options.first(where: { $0.id != "best" && $0.height == qualityHeight }) else {
            check(false, name + ": requested resolution choice exists"); return
        }
        qualityID = choice.id
        manager.selectedQualityID = choice.id
        check(manager.selectedQuality(for: .video).height == qualityHeight, name + ": manual quality selection retained")
        check(choice.selector.contains("[width=3840][height=2160]"), name + ": explicit 4K selector restricts source dimensions")
    }
    check(manager.enqueue(source, mode: .video, qualityID: qualityID), name + ": enqueue actual extractor download")
    check(wait(90) { !manager.items.isEmpty && manager.items.allSatisfy { !$0.status.isActive } }, name + ": real download completes within 90 seconds")
    guard let item = manager.items.first else { check(false, name + ": download row exists"); return }
    check(item.status == .completed, name + ": download completed; \(item.detail ?? item.status.rawValue)")
    guard let file = item.fileURL, fm.fileExists(atPath: file.path) else {
        check(false, name + ": downloaded output exists"); return
    }
    let streams = try probe(file)
    let video = streams.first { $0["codec_type"] as? String == "video" }
    let expectedWidth = expectedHeight == 4320 ? 7680 : 3840
    check(video?["width"] as? Int == expectedWidth && video?["height"] as? Int == expectedHeight, name + ": ffprobe verifies actual saved \(expectedWidth)×\(expectedHeight)")
    check(streams.contains { $0["codec_type"] as? String == "audio" }, name + ": downloaded audio preserved")
    check(video?["codec_name"] as? String == "h264", name + ": source video codec preserved")
    check(item.quality?.width == expectedWidth && item.quality?.height == expectedHeight, name + ": history shows actual downloaded dimensions")
    let original = fixtures.appendingPathComponent("\(expectedHeight)/source.mp4")
    let sourceStreams = try probe(original)
    let sourceVideo = sourceStreams.first { $0["codec_type"] as? String == "video" }
    check(sourceVideo?["height"] as? Int == expectedHeight && sourceVideo?["width"] as? Int == expectedWidth, name + ": generated input is native UHD")
    let sourceHashes = try decodedFrameHashes(original)
    let savedHashes = try decodedFrameHashes(file)
    check(sourceHashes.count == 2 && sourceHashes == savedHashes, name + ": both decoded video frames exactly match source; no upscale or lossy reencode")
    cases.append(["name": name, "source": source, "preview_title": preview.title,
                  "available_heights": tiers, "default_height": maxHeight,
                  "requested_quality": qualityID, "output": file.path,
                  "width": video?["width"] ?? NSNull(), "height": video?["height"] ?? NSNull(),
                  "source_manifest_max_bitrate_kbps": expectedMaxRate,
                  "displayed_quality": item.quality?.label ?? "", "displayed_detail": item.quality?.detail ?? "",
                  "source_frame_hashes": sourceHashes, "output_frame_hashes": savedHashes,
                  "streams": streams])
}

do {
    try exercise("automatic-8k", master: "master.m3u8", expectedHeight: 4320)
    try exercise("manual-4k", master: "master.m3u8", expectedHeight: 2160, qualityHeight: 2160)
    try exercise("automatic-4k", master: "master-4k.m3u8", expectedHeight: 2160)
} catch {
    check(false, "Unexpected test error: \(error)")
}
let failed = checks.filter { ($0["passed"] as? Bool) == false }.count
let report: [String: Any] = ["created_at": ISO8601DateFormatter().string(from: Date()),
    "fixture_kind": "Locally generated native 1080p, 4K and 8K HLS with AAC audio; 2 frames / 1 fps / 2 seconds",
    "network_scope": "Loopback HTTP only; explicitly anonymous; no browser profiles or keychain",
    "bitrate_note": "Manifest BANDWIDTH is a source estimate, not a measured constant bitrate.",
    "passed": checks.count - failed, "failed": failed, "checks": checks, "cases": cases]
try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    .write(to: out.appendingPathComponent("report.json"))
let log = checks.map { "\(($0["passed"] as? Bool) == true ? "PASS" : "FAIL"): \($0["check"] as? String ?? "")" }.joined(separator: "\n")
try Data((log + "\nUHD RESULT: \(checks.count - failed) passed, \(failed) failed\n").utf8)
    .write(to: out.appendingPathComponent("report.log"))
print("UHD RESULT: \(checks.count - failed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
