import AppKit
import Combine
import Foundation

let fm = FileManager.default
let project = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
let tests = project.appendingPathComponent("Tests", isDirectory: true)
let out = tests.appendingPathComponent("out", isDirectory: true)
let resources = project.appendingPathComponent("Resources", isDirectory: true)
try? fm.removeItem(at: out)
try fm.createDirectory(at: out, withIntermediateDirectories: true)
var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() { passed += 1 }
    else { failed += 1; print("FAIL: \(message)") }
}

@discardableResult
func wait(_ seconds: TimeInterval = 25, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

func run(_ executable: URL, _ arguments: [String]) throws -> (Int32, String) {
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
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func manager(_ name: String, toolResources: URL? = nil) -> DownloadManager {
    DownloadManager(resources: toolResources ?? resources,
                    storage: out.appendingPathComponent(name + "-state", isDirectory: true),
                    destination: out.appendingPathComponent(name + "-downloads", isDirectory: true),
                    browser: SessionBrowser.none)
}

// Synthetic tools record arguments and emit fixture output. They never call a
// real extractor and therefore never open browser profiles or account stores.
func syntheticResources(_ name: String, script: String) throws -> URL {
    let result = out.appendingPathComponent(name + "-resources", isDirectory: true)
    let tools = result.appendingPathComponent("tools", isDirectory: true)
    try fm.createDirectory(at: tools, withIntermediateDirectories: true)
    for tool in ["ffmpeg", "ffprobe", "deno"] {
        try fm.createSymbolicLink(at: tools.appendingPathComponent(tool), withDestinationURL: resources.appendingPathComponent("tools/" + tool))
    }
    let executable = tools.appendingPathComponent("yt-dlp")
    try Data(("#!/bin/sh\n" + script).utf8).write(to: executable)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return result
}

func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func awaitAll(_ manager: DownloadManager, seconds: TimeInterval = 25) {
    expect(wait(seconds) { !manager.items.isEmpty && manager.items.allSatisfy { !$0.status.isActive } }, "queue finished within \(seconds)s; \(manager.items.map { "\($0.status.rawValue): \($0.detail ?? "")" })")
}

let fixture = tests.appendingPathComponent("fixtures", isDirectory: true)
try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
let media = fixture.appendingPathComponent("media.mp4")
let encode = try run(resources.appendingPathComponent("tools/ffmpeg"), ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24", "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=44100", "-t", "2", "-c:v", "libx264", "-threads", "1", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", media.path])
expect(encode.0 == 0, "fixture encode: \(encode.1)")
let portFile = out.appendingPathComponent("server-port.txt")
let server = Process()
server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
server.arguments = [tests.appendingPathComponent("fixture_server.py").path, fixture.path, portFile.path]
server.standardOutput = FileHandle.nullDevice
server.standardError = FileHandle.nullDevice
try server.run()
defer { if server.isRunning { server.terminate() } }
guard wait(10, until: { fm.fileExists(atPath: portFile.path) }),
      let port = try? String(contentsOf: portFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
    print("FAIL: fixture server did not start"); exit(1)
}
let base = "http://127.0.0.1:\(port)"

// Input validation cannot start remote work or partially enqueue a malformed batch.
let validation = manager("validation")
for input in ["", "example.com", "file:///etc/passwd", "ftp://example.com/a", "https://user:secret@example.com/a", "https://example.com/a\0", "https://example.com\nhttps://bad.test"] {
    expect(DownloadManager.normalizedURL(input) == nil, "reject invalid URL \(input.debugDescription)")
}
expect(DownloadManager.normalizedURL("  HTTPS://example.com/a?q=1  ")?.scheme == "https", "normalize scheme and surrounding whitespace")
expect(!validation.enqueue("\(base)/unicode\ninvalid", mode: .file) && validation.items.isEmpty, "invalid batch is atomic")
expect(!validation.enqueue(Array(repeating: base + "/unicode", count: 31).joined(separator: "\n"), mode: .file), "batch limit")
expect(validation.engineReady, "bundled tools executable")
print("PASS: input validation")

// Sanitize traversal and unusual filenames, keep each result in its chosen folder.
for name in ["../../escape.txt", "..\\escape.txt", ".", "..", "...", " / : \n", String(repeating: "文", count: 200) + ".txt"] {
    let clean = DirectTransfer.safeName(name)
    expect(!clean.isEmpty && clean != "." && clean != "..", "nonempty safe filename for \(name.prefix(20))")
    expect(!clean.contains("/") && !clean.contains("\\") && clean.utf8.count <= 255, "filename containment and length for \(name.prefix(20))")
}
let names = out.appendingPathComponent("names", isDirectory: true)
try fm.createDirectory(at: names, withIntermediateDirectories: true)
try Data("existing".utf8).write(to: names.appendingPathComponent("arquivo.txt"))
try Data("existing".utf8).write(to: names.appendingPathComponent("arquivo (2).txt"))
expect(DownloadManager.uniqueTarget(for: "arquivo.txt", in: names).lastPathComponent == "arquivo (3).txt", "collision suffix increments")
expect(DownloadManager.uniqueTarget(for: "../../escape.txt", in: names).deletingLastPathComponent() == names, "target stays in destination")
print("PASS: filename containment and collisions")

let direct = manager("direct")
expect(direct.enqueue(base + "/unicode", mode: .file), "enqueue direct download")
awaitAll(direct)
let unicode = direct.items.first!
expect(unicode.status == .completed, "direct completed: \(unicode.detail ?? "")")
expect(unicode.fileURL?.lastPathComponent == "Relatório – ação.txt", "Unicode Content-Disposition preserved: \(unicode.fileURL?.lastPathComponent ?? "nil")")
expect(unicode.fileURL.flatMap { try? Data(contentsOf: $0) } == Data("conteúdo de teste\n".utf8), "direct file bytes")
expect(direct.enqueue(base + "/unicode", mode: .file), "enqueue completed URL again")
awaitAll(direct)
expect(direct.items.first?.fileURL?.lastPathComponent == "Relatório – ação (2).txt", "direct repeated download collision")
expect((try? fm.contentsOfDirectory(atPath: direct.destination.path).filter { $0.hasPrefix(".linklivre-") }.isEmpty) == true, "no completed scratch directories")
let reloaded = DownloadManager(resources: resources, storage: out.appendingPathComponent("direct-state"), destination: direct.destination, browser: SessionBrowser.none)
expect(reloaded.items.count == 2 && reloaded.items.allSatisfy { $0.status == .completed && $0.fileURL != nil }, "completed history survives restart")
print("PASS: direct downloads, Unicode, collisions and history")

let batch = manager("batch")
expect(batch.enqueue("\(base)/slow\n\(base)/slow\n\(base)/file", mode: .file), "batch enqueue")
expect(batch.items.count == 2, "active duplicate eliminated")
expect(wait(10) { (batch.items.first { $0.source.hasSuffix("/slow") }?.progress ?? 0) > 0 }, "slow transfer makes progress")
let slow = batch.items.first { $0.source.hasSuffix("/slow") }!
batch.cancel(slow.id)
awaitAll(batch)
expect(batch.items.first { $0.id == slow.id }?.status == .cancelled, "active transfer cancelled")
expect(batch.items.first { $0.source.hasSuffix("/file") }?.status == .completed, "queue advances after cancel")
expect((try? fm.contentsOfDirectory(atPath: batch.destination.path)) == ["arquivo.txt"], "cancelled partial removed")
print("PASS: batch dedupe, cancellation and queue continuation")

let failure = manager("failure")
expect(failure.enqueue(base + "/missing", mode: .file), "enqueue missing")
awaitAll(failure)
expect(failure.items.first?.status == .failed && failure.items.first?.detail?.contains("removido") == true, "HTTP error is friendly")
failure.retry(failure.items.first!.id)
awaitAll(failure)
expect(failure.items.count == 1 && failure.items.first?.status == .failed, "retry reuses the failed row")
failure.removeFinished()
expect(failure.items.isEmpty, "clear history")
print("PASS: failure, retry and clear")

let interruptedStorage = out.appendingPathComponent("interrupted-state", isDirectory: true)
try fm.createDirectory(at: interruptedStorage, withIntermediateDirectories: true)
var interrupted = DownloadItem(source: base + "/slow", title: "Interrupted", mode: .file)
interrupted.status = .downloading
interrupted.progress = 0.4
var done = DownloadItem(source: base + "/file", title: "Done", mode: .file)
done.status = .completed
done.fileURL = names.appendingPathComponent("arquivo.txt")
try JSONEncoder().encode([interrupted, done]).write(to: interruptedStorage.appendingPathComponent("history.json"))
let restored = DownloadManager(resources: resources, storage: interruptedStorage, destination: out.appendingPathComponent("interrupted-downloads"), browser: SessionBrowser.none)
expect(restored.items[0].status == .cancelled && restored.items[0].progress == nil, "interrupted work is safe after restart")
expect(restored.items[1].status == .completed && restored.items[1].fileURL == done.fileURL, "completed history preserved")
print("PASS: interruption persistence")

// Real bundled extractor and conversion processes, using a local media fixture.
let video = manager("video")
expect(video.enqueue(base + "/page", mode: .video), "enqueue video page")
awaitAll(video, seconds: 60)
expect(video.items.first?.status == .completed, "video completed: \(video.items.first?.detail ?? "")")
if let path = video.items.first?.fileURL {
    let probe = try run(resources.appendingPathComponent("tools/ffprobe"), ["-v", "error", "-show_entries", "format=format_name:stream=codec_type", "-of", "json", path.path])
    expect(path.pathExtension == "mp4" && probe.0 == 0 && probe.1.contains("video") && probe.1.contains("audio") && probe.1.contains("mp4"), "video has audio and MP4 container: \(probe.1)")
}

let audio = manager("audio")
expect(audio.enqueue(base + "/media.mp4", mode: .audio), "enqueue audio extraction")
awaitAll(audio, seconds: 60)
expect(audio.items.first?.status == .completed, "audio completed: \(audio.items.first?.detail ?? "")")
if let path = audio.items.first?.fileURL {
    let probe = try run(resources.appendingPathComponent("tools/ffprobe"), ["-v", "error", "-show_entries", "format=format_name:stream=codec_name,codec_type", "-of", "json", path.path])
    expect(path.pathExtension == "mp3" && probe.0 == 0 && probe.1.contains("mp3") && probe.1.contains("audio") && !probe.1.contains("video"), "audio converted to MP3 with no video stream: \(probe.1)")
}
let html = manager("html")
expect(html.enqueue(base + "/plain-page", mode: .video), "enqueue page with no media")
awaitAll(html, seconds: 60)
expect(html.items.first?.status == .failed && html.items.first?.fileURL == nil, "HTML is not silently saved as video")
print("PASS: real video download, audio conversion and page rejection")

let extractorCancel = manager("extractor-cancel")
expect(extractorCancel.enqueue("\(base)/slow-media.mp4\n\(base)/media.mp4", mode: .video), "enqueue cancellable extractor batch")
expect(wait(20) {
    extractorCancel.items.first { $0.source.hasSuffix("/slow-media.mp4") }?.status == .downloading
}, "extractor transfer starts")
let extractorSlow = extractorCancel.items.first { $0.source.hasSuffix("/slow-media.mp4") }!
extractorCancel.cancel(extractorSlow.id)
awaitAll(extractorCancel, seconds: 30)
expect(extractorCancel.items.first { $0.id == extractorSlow.id }?.status == .cancelled, "extractor process cancels")
expect(extractorCancel.items.first { $0.source.hasSuffix("/media.mp4") && !$0.source.hasSuffix("/slow-media.mp4") }?.status == .completed, "queue advances after extractor cancellation")
expect((try? fm.contentsOfDirectory(atPath: extractorCancel.destination.path).filter { $0.hasPrefix(".linklivre-") }.isEmpty) == true, "extractor cancellation cleans partial files")
print("PASS: extractor cancellation and queue continuation")

// Closing the app stops current work, prevents the queued job from starting,
// persists cancellations and removes only this manager's scratch directory.
for mode in [DownloadMode.file, .video] {
    let name = "shutdown-" + mode.rawValue
    let closing = manager(name)
    let slowPath = mode == .file ? "/slow" : "/slow-media.mp4"
    let nextPath = mode == .file ? "/file" : "/media.mp4"
    expect(closing.enqueue(base + slowPath + "\n" + base + nextPath, mode: mode), "enqueue shutdown fixture \(mode)")
    expect(wait(20) {
        guard let active = closing.items.first(where: { $0.source.hasSuffix(slowPath) }) else { return false }
        return mode == .file ? (active.progress ?? 0) > 0 : active.status == .downloading
    }, "active transfer before shutdown \(mode)")
    let unrelated = closing.destination.appendingPathComponent(".linklivre-unrelated", isDirectory: true)
    try fm.createDirectory(at: unrelated, withIntermediateDirectories: true)
    let currentScratch = try fm.contentsOfDirectory(at: closing.destination, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix(".linklivre-") && $0 != unrelated }
    expect(currentScratch.count == 1, "one active scratch folder before shutdown \(mode)")
    closing.shutdown()
    expect(currentScratch.allSatisfy { !fm.fileExists(atPath: $0.path) }, "shutdown removes active scratch immediately \(mode)")
    expect(fm.fileExists(atPath: unrelated.path), "shutdown preserves unrelated scratch directory \(mode)")
    expect(closing.items.count == 2 && closing.items.allSatisfy { $0.status == .cancelled && $0.progress == nil }, "shutdown cancels active and queued jobs \(mode)")
    let savedHistory = try JSONDecoder().decode([DownloadItem].self, from: Data(contentsOf: out.appendingPathComponent(name + "-state/history.json")))
    expect(savedHistory.count == 2 && savedHistory.allSatisfy { $0.status == .cancelled && $0.progress == nil }, "shutdown persists cancelled state \(mode)")
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    expect(closing.items.allSatisfy { $0.status == .cancelled } && currentScratch.allSatisfy { !fm.fileExists(atPath: $0.path) }, "shutdown completion cannot revive queue or scratch \(mode)")
    expect(!closing.enqueue(base + nextPath, mode: mode), "shutdown rejects new work \(mode)")
}
print("PASS: app shutdown cleanup and cancellation persistence")

// A tool cannot use a reported pathname to move an existing file outside the job.
let fakeResources = out.appendingPathComponent("fake-resources", isDirectory: true)
let fakeTools = fakeResources.appendingPathComponent("tools", isDirectory: true)
try fm.createDirectory(at: fakeTools, withIntermediateDirectories: true)
for tool in ["ffmpeg", "ffprobe", "deno"] {
    try fm.createSymbolicLink(at: fakeTools.appendingPathComponent(tool), withDestinationURL: resources.appendingPathComponent("tools/" + tool))
}
let outside = out.appendingPathComponent("must-stay-outside.txt")
try Data("protected fixture".utf8).write(to: outside)
let quotedPath = String(data: try JSONSerialization.data(withJSONObject: outside.path, options: [.fragmentsAllowed]), encoding: .utf8)!
let line = ("LL_FILE:" + quotedPath).replacingOccurrences(of: "'", with: "'\\''")
let fakeExtractor = fakeTools.appendingPathComponent("yt-dlp")
try Data("#!/bin/sh\nprintf '%s\\n' '\(line)'\n".utf8).write(to: fakeExtractor)
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeExtractor.path)
let containment = manager("reported-path", toolResources: fakeResources)
expect(containment.enqueue(base + "/file", mode: .video), "enqueue pathname containment fixture")
awaitAll(containment)
expect(containment.items.first?.status == .failed && containment.items.first?.fileURL == nil, "outside reported path is rejected")
expect((try? Data(contentsOf: outside)) == Data("protected fixture".utf8), "outside file remains in place")
print("PASS: reported output path containment")

// Distinguish account requirements from temporary bot checks and other errors.
let errorCases: [(String, DownloadIssue)] = [
    ("ERROR: Sign in to confirm you're not a bot. Use --cookies-from-browser.", .botCheck),
    ("ERROR: Sign in to confirm you’re not a bot.", .botCheck),
    ("CAPTCHA verification required", .botCheck),
    ("ERROR: Private video. Sign in if you've been granted access", .authentication),
    ("This video is age-restricted. Please confirm your age", .authentication),
    ("Login required for registered users", .authentication),
    ("Members-only video; join this channel", .authentication),
    ("Could not copy Chrome cookie database", .browserAccess),
    ("Failed to decrypt cookies using Keychain", .browserAccess),
    ("Could not read Safari Cookies.binarycookies: permission denied", .browserAccess),
    ("HTTP Error 403: Forbidden", .blocked),
    ("HTTP Error 429: Too Many Requests", .blocked),
    ("HTTP Error 404: Not Found", .unavailable),
    ("Video removed or unavailable", .unavailable),
    ("Connection timed out", .network),
    ("Unable to resolve hostname", .network),
    ("Unsupported URL", .unsupported),
    ("No video found in HTML", .unsupported),
    ("No space left on device", .storage),
    ("Permission denied while saving output", .storage),
    ("This video is DRM protected", .drm),
    ("Some other extractor failure", .unknown),
    ("Cookie warning with no login requirement", .unknown)
]
for (message, expected) in errorCases {
    expect(DownloadManager.classifyError(message) == expected, "error classification \(expected): \(message)")
}
expect(DownloadManager.friendlyError("Sign in to confirm you're not a bot") != DownloadManager.friendlyError("Private video. Sign in"), "bot verification has a distinct explanation")
for issue in [DownloadIssue.authentication, .botCheck, .browserAccess, .blocked, .unavailable, .network, .unsupported, .storage, .drm, .unknown] {
    var row = DownloadItem(source: base, title: "Fixture", mode: .video)
    row.issue = issue
    expect(row.requiresAccount == [.authentication, .botCheck, .browserAccess].contains(issue), "account action only shown for account-related issue \(issue)")
}
print("PASS: distinct account, bot-check and transport error classification")

// Opt-in is tested through a recorder executable, never a real browser reader.
let argumentSource = "https://example.invalid/watch?v=fixture&literal=--cookies-from-browser"
for browser in SessionBrowser.allCases {
    let name = "browser-arguments-" + browser.rawValue
    let argumentsFile = out.appendingPathComponent(name + ".txt")
    let synthetic = try syntheticResources(name, script:
        "printf '%s\\n' \"$@\" > \(shellQuoted(argumentsFile.path))\n" +
        "printf '%s\\n' 'ERROR: Private video. Sign in to access this fixture.'\nexit 1\n")
    let subject = manager(name, toolResources: synthetic)
    expect(subject.sessionBrowser == .none, "test manager starts without an account")
    subject.sessionBrowser = browser
    expect(subject.enqueue(argumentSource, mode: .video), "enqueue synthetic browser \(browser)")
    awaitAll(subject)
    let args = try String(contentsOf: argumentsFile, encoding: .utf8).split(separator: "\n").map(String.init)
    let cookieIndexes = args.indices.filter { args[$0] == "--cookies-from-browser" }
    if browser == .none {
        expect(cookieIndexes.isEmpty, "anonymous run has no browser-cookie option")
    } else {
        expect(cookieIndexes.count == 1 && cookieIndexes[0] + 1 < args.count && args[cookieIndexes[0] + 1] == browser.rawValue, "only selected browser passed after opt-in \(browser)")
    }
    expect(!args.contains("--cookies") && !args.contains("--cookies-file"), "browser cookies are never exported to a file \(browser)")
    expect(args.suffix(2) == ["--", argumentSource], "source preserved as one positional argument \(browser)")
    expect(subject.items.first?.issue == .authentication && subject.items.first?.requiresAccount == true, "synthetic auth failure stored \(browser)")
    let rowID = subject.items.first!.id
    subject.sessionBrowser = .none
    subject.retry(rowID)
    expect(subject.items.count == 1 && subject.items.first?.issue == nil, "retry clears account error before starting \(browser)")
    awaitAll(subject)
    let retried = try String(contentsOf: argumentsFile, encoding: .utf8).split(separator: "\n").map(String.init)
    expect(!retried.contains("--cookies-from-browser"), "switching to anonymous removes cookie option on retry \(browser)")
    let stored = try JSONDecoder().decode([DownloadItem].self, from: Data(contentsOf: out.appendingPathComponent(name + "-state/history.json")))
    expect(stored.first?.issue == .authentication, "issue persists with history \(browser)")
}
print("PASS: explicit browser argument selection and anonymous retry")

// A temporary bot check gets exactly one anonymous retry, without adding cookies.
for succeedsOnRetry in [false, true] {
    let name = "bot-retry-" + (succeedsOnRetry ? "success" : "failure")
    let runsFile = out.appendingPathComponent(name + "-runs.txt")
    let argsFile = out.appendingPathComponent(name + "-args.txt")
    let marker = out.appendingPathComponent(name + "-seen")
    var script = "printf '%s\\n' run >> \(shellQuoted(runsFile.path))\nprintf '%s\\n' \"$@\" >> \(shellQuoted(argsFile.path))\n"
    if succeedsOnRetry {
        script += "if [ -f \(shellQuoted(marker.path)) ]; then\n  /bin/cp \(shellQuoted(media.path)) success.mp4\n  printf 'LL_FILE:\"%s/success.mp4\"\\n' \"$PWD\"\n  exit 0\nfi\n/usr/bin/touch \(shellQuoted(marker.path))\n"
    }
    script += "printf '%s\\n' \"ERROR: Sign in to confirm you're not a bot.\"\nexit 1\n"
    let subject = manager(name, toolResources: try syntheticResources(name, script: script))
    expect(subject.enqueue(argumentSource, mode: .video), "enqueue anonymous bot retry fixture")
    awaitAll(subject, seconds: 10)
    let invocations = try String(contentsOf: runsFile, encoding: .utf8).split(separator: "\n")
    let args = try String(contentsOf: argsFile, encoding: .utf8).split(separator: "\n")
    expect(invocations.count == 2, "bot check receives exactly one automatic retry")
    expect(!args.contains("--cookies-from-browser"), "bot retry remains anonymous")
    if succeedsOnRetry {
        expect(subject.items.first?.status == .completed && subject.items.first?.issue == nil && subject.items.first?.requiresAccount == false, "transient bot check can finish anonymously")
    } else {
        expect(subject.items.first?.status == .failed && subject.items.first?.issue == .botCheck && subject.items.first?.requiresAccount == true, "persistent bot check ends with the correct action")
    }
}
print("PASS: bounded anonymous bot-check recovery")

// Old history has no issue key. Loading it must not imply private content.
let legacyStorage = out.appendingPathComponent("legacy-auth-state", isDirectory: true)
try fm.createDirectory(at: legacyStorage, withIntermediateDirectories: true)
var oldRow = DownloadItem(source: argumentSource, title: "Legacy", mode: .video)
oldRow.status = .failed
oldRow.detail = "Esse conteúdo exige acesso à conta. Use um link público."
let encodedOld = try JSONEncoder().encode([oldRow])
var legacyJSON = try JSONSerialization.jsonObject(with: encodedOld) as! [[String: Any]]
legacyJSON[0].removeValue(forKey: "issue")
try JSONSerialization.data(withJSONObject: legacyJSON).write(to: legacyStorage.appendingPathComponent("history.json"))
let legacy = DownloadManager(resources: resources, storage: legacyStorage, destination: out.appendingPathComponent("legacy-auth-downloads"), browser: SessionBrowser.none)
expect(legacy.items.count == 1 && legacy.items.first?.issue == nil && legacy.items.first?.quality == nil, "legacy history decodes without issue or quality fields")
expect(legacy.items.first?.detail != oldRow.detail && legacy.items.first?.requiresAccount == false, "legacy generic error no longer asserts access restriction")
print("PASS: legacy authentication message migration")


// Quality metadata never imposes a lower-resolution codec/container preference.
let qualityFixtures = tests.appendingPathComponent("quality-fixtures", isDirectory: true)
let landscapeData = try Data(contentsOf: qualityFixtures.appendingPathComponent("landscape.json"))
let portraitData = try Data(contentsOf: qualityFixtures.appendingPathComponent("portrait.json"))
let missingRateData = try Data(contentsOf: qualityFixtures.appendingPathComponent("missing-bitrate.json"))
let landscapePreview = try MediaPreview.parse(landscapeData, source: "https://example.invalid/highest")
let portraitPreview = try MediaPreview.parse(portraitData, source: "https://example.invalid/portrait")
let missingRatePreview = try MediaPreview.parse(missingRateData, source: "https://example.invalid/unknown")
expect(landscapePreview.videoOptions.first?.id == "best", "maximum is the first video option")
expect(landscapePreview.videoOptions.first?.height == 2160 && landscapePreview.videoOptions.first?.width == 3840, "4K AV1/WebM outranks 1080 H264/MP4 even when 1080 has higher bitrate")
expect(landscapePreview.videoOptions.first?.label.contains("2160p") == true, "highest resolution is visible")
expect(landscapePreview.videoOptions.first?.selector == "bv*+ba/b/bv*", "maximum selector has no codec, resolution or container cap")
expect(landscapePreview.videoOptions.dropFirst().map { $0.height ?? 0 } == [2160, 1080, 360], "available resolution tiers sorted descending")
expect(landscapePreview.videoOptions.allSatisfy { !$0.selector.contains("avc") && !$0.selector.contains("h264") && !$0.selector.contains("ext=") }, "catalog has no codec/container restrictions")
expect(missingRatePreview.videoOptions.first?.bitrateKbps == nil && missingRatePreview.audioOptions.first?.bitrateKbps == nil, "unknown video/audio bitrates stay unknown")
expect(missingRatePreview.videoOptions.first?.detail?.contains("b/s") != true && missingRatePreview.audioOptions.first?.detail == nil, "missing bitrate is not displayed as an invented rate")
expect(portraitPreview.videoOptions.first?.label.contains("1080p") == true && portraitPreview.videoOptions.first?.width == 1080 && portraitPreview.videoOptions.first?.height == 1920, "portrait tier uses short dimension and retains source dimensions")
for option in portraitPreview.videoOptions.dropFirst() {
    let width = option.width!, height = option.height!
    expect(option.selector.components(separatedBy: "/").allSatisfy { $0.contains("[width=\(width)]") && $0.contains("[height=\(height)]") }, "every portrait selector fallback has exact dimensions")
    expect(!option.selector.contains("<="), "resolution selection does not silently upscale or switch tiers")
}
let quality1080 = landscapePreview.videoOptions.first { $0.height == 1080 }!
print("PASS: source quality tiers, unknown bitrates and strict portrait selectors")

// Exercise the bundled selector against controlled metadata without downloading
// the 4K URLs. This catches codec preferences that would downgrade resolution.
func simulateSelection(_ fixtureFile: URL, selector: String) throws -> (Int32, [String: Any]?, String) {
    let result = try run(resources.appendingPathComponent("tools/yt-dlp"), ["--ignore-config", "--no-warnings", "--simulate", "--skip-download", "--dump-single-json", "--load-info-json", fixtureFile.path, "-f", selector, "-S", "res,fps,br", "--format-sort-force"])
    let object = result.1.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    return (result.0, object, result.1)
}
let selectedMaximum = try simulateSelection(qualityFixtures.appendingPathComponent("landscape.json"), selector: landscapePreview.videoOptions[0].selector)
expect(selectedMaximum.0 == 0 && (selectedMaximum.1?["height"] as? Int) == 2160 && (selectedMaximum.1?["vcodec"] as? String)?.hasPrefix("av01") == true, "actual bundled selector keeps highest AV1 4K format")
let selected1080 = try simulateSelection(qualityFixtures.appendingPathComponent("landscape.json"), selector: quality1080.selector)
expect(selected1080.0 == 0 && (selected1080.1?["height"] as? Int) == 1080, "explicit 1080p selector uses exactly 1080p")
var without1080 = try JSONSerialization.jsonObject(with: landscapeData) as! [String: Any]
without1080["formats"] = (without1080["formats"] as! [[String: Any]]).filter { ($0["height"] as? Int) != 1080 }
let vanishedFixture = out.appendingPathComponent("vanished-1080.json")
try JSONSerialization.data(withJSONObject: without1080).write(to: vanishedFixture)
let vanished1080 = try simulateSelection(vanishedFixture, selector: quality1080.selector)
expect(vanished1080.0 != 0, "unavailable explicit tier fails instead of silently choosing 4K")
if let selected = selectedMaximum.1 {
    let selectedPreview = try MediaPreview.parse(JSONSerialization.data(withJSONObject: selected), source: "https://example.invalid/highest")
    expect(selectedPreview.audioOptions.first?.bitrateKbps == (selected["abr"] as? NSNumber)?.doubleValue, "preview audio bitrate matches the extractor-selected source stream")
    expect(selectedPreview.videoOptions.first?.bitrateKbps == (selected["tbr"] as? NSNumber)?.doubleValue, "preview total bitrate matches selected video plus selected audio")
}

var videoOnly = try JSONSerialization.jsonObject(with: landscapeData) as! [String: Any]
videoOnly["formats"] = (videoOnly["formats"] as! [[String: Any]]).filter { ($0["vcodec"] as? String) != "none" }
let videoOnlyFixture = out.appendingPathComponent("video-only.json")
try JSONSerialization.data(withJSONObject: videoOnly).write(to: videoOnlyFixture)
let selectedSilent = try simulateSelection(videoOnlyFixture, selector: landscapePreview.videoOptions[0].selector)
expect(selectedSilent.0 == 0 && (selectedSilent.1?["height"] as? Int) == 2160, "silent video still selects highest source without requiring an audio stream")
print("PASS: bundled highest/explicit selectors and selected-source bitrate consistency")

// The metadata subprocess is a fixture reader. It records arguments and never
// opens a browser profile, contacts a site or downloads media.
let inspectionLog = out.appendingPathComponent("inspection-arguments.txt")
let downloadLog = out.appendingPathComponent("quality-download-arguments.txt")
let inspectScript = """
printf '%s\\n' "$@" > \(shellQuoted(inspectionLog.path))
metadata=0
for argument do
  [ "$argument" = "--dump-single-json" ] && metadata=1
  source="$argument"
done
if [ "$metadata" = 1 ]; then
  case "$source" in
    */slow) /bin/sleep 2; /bin/cat \(shellQuoted(qualityFixtures.appendingPathComponent("portrait.json").path));;
    */invalid-json) printf 'this is not JSON\\n';;
    *) /bin/cat \(shellQuoted(qualityFixtures.appendingPathComponent("landscape.json").path));;
  esac
  exit 0
fi
printf '%s\\n' "$@" > \(shellQuoted(downloadLog.path))
printf '%s\\n' 'ERROR: synthetic download failure'
exit 1
"""
let inspectionResources = try syntheticResources("quality-preview", script: inspectScript)
let inspection = manager("quality-preview", toolResources: inspectionResources)
let fastURL = "https://example.invalid/quick"
inspection.inspect(fastURL, mode: .video)
expect(wait(10) { inspection.preview?.source == fastURL && !inspection.isInspecting }, "metadata inspection populates current source")
expect(inspection.items.isEmpty && inspection.previewError == nil, "preview does not enqueue downloads")
expect(inspection.selectedQualityID == "best", "preview defaults to maximum quality")
let inspectionArgs = try String(contentsOf: inspectionLog, encoding: .utf8).split(separator: "\n").map(String.init)
expect(inspectionArgs.contains("--skip-download") && inspectionArgs.contains("--dump-single-json") && !inspectionArgs.contains("--cookies-from-browser"), "preview is metadata-only and anonymous")
expect(inspection.enqueue(fastURL, mode: .video), "enqueue default quality")
awaitAll(inspection)
let maximumArgs = try String(contentsOf: downloadLog, encoding: .utf8).split(separator: "\n").map(String.init)
let formatIndex = maximumArgs.firstIndex(of: "-f")
expect(formatIndex != nil && maximumArgs[formatIndex! + 1] == "bv*+ba/b/bv*", "default download requests maximum available source")
expect(maximumArgs.contains("res,fps,br") && maximumArgs.contains("--format-sort-force"), "default sorting prioritizes resolution then FPS then source bitrate")
expect(!maximumArgs.contains(where: { $0.contains("vcodec:h264") || $0.contains("[ext=mp4]") || $0.contains("[height<=") }), "default download has no H264, MP4 or height restriction")
inspection.selectedQualityID = quality1080.id
expect(inspection.enqueue(fastURL, mode: .video, qualityID: quality1080.id), "enqueue explicitly selected tier")
awaitAll(inspection)
let explicitArgs = try String(contentsOf: downloadLog, encoding: .utf8).split(separator: "\n").map(String.init)
let explicitIndex = explicitArgs.firstIndex(of: "-f")
expect(explicitIndex != nil && explicitArgs[explicitIndex! + 1] == quality1080.selector, "chosen resolution reaches extractor unchanged")
expect(inspection.items.first?.quality?.id == quality1080.id, "chosen quality remains attached to queued history item")
let storedQuality = try JSONDecoder().decode([DownloadItem].self, from: Data(contentsOf: out.appendingPathComponent("quality-preview-state/history.json")))
expect(storedQuality.first?.quality?.selector == quality1080.selector, "chosen quality selector survives persistence")

let slowURL = "https://example.invalid/slow"
inspection.inspect(slowURL, mode: .video)
expect(wait(5) { inspection.isInspecting }, "slow metadata inspection starts")
expect(wait(5) { (try? String(contentsOf: inspectionLog, encoding: .utf8).contains(slowURL)) == true }, "slow metadata subprocess actually started")
inspection.inspect(fastURL, mode: .video)
expect(wait(10) { inspection.preview?.source == fastURL && !inspection.isInspecting }, "new source replaces slow inspection")
RunLoop.main.run(until: Date().addingTimeInterval(2.3))
expect(inspection.preview?.source == fastURL, "stale metadata cannot overwrite new preview")
inspection.inspect(slowURL, mode: .video)
expect(wait(5) { (try? String(contentsOf: inspectionLog, encoding: .utf8).contains(slowURL)) == true }, "second slow metadata subprocess started")
inspection.inspect(slowURL, mode: .file)
RunLoop.main.run(until: Date().addingTimeInterval(2.3))
expect(inspection.preview == nil && !inspection.isInspecting && inspection.previewError == nil, "file mode cancels and clears media preview")
inspection.inspect("https://example.invalid/invalid-json", mode: .video)
expect(wait(10) { inspection.previewError != nil && !inspection.isInspecting }, "invalid metadata returns a concise error")
expect(inspection.preview == nil, "invalid metadata does not preserve unrelated quality options")
inspection.inspect("", mode: .video)
expect(inspection.preview == nil && !inspection.isInspecting && inspection.previewError == nil, "empty input clears metadata and errors")
print("PASS: metadata-only preview, highest default, explicit quality and stale-process cancellation")

print("RESULT: \(passed) assertions passed; \(failed) failed")
exit(failed == 0 ? 0 : 1)
