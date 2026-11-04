import Foundation
import AppKit
let project = URL(fileURLWithPath: CommandLine.arguments[1])
let work = project.deletingLastPathComponent().appendingPathComponent("work/album-support")
var passed = 0
func check(_ condition: Bool, _ label: String) {
    guard condition else { print("FAIL: \(label)"); exit(1) }
    passed += 1; print("PASS: \(label)")
}
func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end && !condition() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return condition()
}
let publicLink = "https://photos.google.com/share/test?key=key"
check(GooglePhotosAlbum.recognizes(URL(string: publicLink)!), "recognizes album")
check(!GooglePhotosAlbum.recognizes(URL(string: "https://photos.google.com.evil.test/share/test")!), "rejects lookalike host")
let photo: [Any] = ["photo", ["https://lh3.googleusercontent.com/photo", 1920, 1080]]
let video: [Any] = ["video", ["https://lh3.googleusercontent.com/video", 1920, 1080], 0, "", 0, 0, [], [], 0, ["76647426": [1]]]
let bad: [Any] = ["bad", ["https://example.com/steal", 1, 1]]
let data = try JSONSerialization.data(withJSONObject: [NSNull(), [photo, video, bad], "next", ["album", "Title"]])
let page = try GooglePhotosAlbum.parsePage(data)
check(page.media.count == 2 && page.next == "next", "parses photo/video and cursor, excludes non-Google media")
check(page.media[0].url.absoluteString.hasSuffix("=d") && page.media[1].url.absoluteString.hasSuffix("=dv"), "requests original photo and video")
let html = "AF_initDataCallback({key: 'ds:1', hash: '2', data:\(String(decoding: data, as: UTF8.self)), sideChannel: {}});"
check(try GooglePhotosAlbum.parsePage(GooglePhotosAlbum.initialData(html)).media.count == 2, "parses initial page")
let rpc = try JSONSerialization.data(withJSONObject: [["wrb.fr", "snAcKc", String(decoding: data, as: UTF8.self)]])
check(try GooglePhotosAlbum.parsePage(GooglePhotosAlbum.rpcData(")]}'\n42\n" + String(decoding: rpc, as: UTF8.self))).next == "next", "parses pagination response")
let manager = DownloadManager(resources: project.appendingPathComponent("Resources"), storage: work.appendingPathComponent("state"), destination: work.appendingPathComponent("downloads"), browser: SessionBrowser.none)
if CommandLine.arguments.count > 2 {
    let source = CommandLine.arguments[2]
    manager.inspect(source, mode: .video)
    check(wait(90) { !manager.isInspecting }, "inspection completes")
    check(manager.album != nil, "live album accessible: \(manager.previewError ?? "")")
    let album = manager.album!
    check(album.media.count > 300, "all pages loaded: \(album.media.count) files")
    check(Set(album.media.map(\.id)).count == album.media.count, "deduplicates album")
    print("VIDEOS: \(album.videoCount), PHOTOS: \(album.media.count - album.videoCount)")
    let testURL = (try? String(contentsOf: work.appendingPathComponent("test-video-url.txt"))).flatMap(URL.init(string:)) ?? album.media.first(where: \.isVideo)!.url
    manager.album = GooglePhotosAlbum(source: source, title: "Test", media: [AlbumMedia(id: "test", url: testURL, isVideo: true)])
    check(manager.enqueue(source, mode: .video), "album enqueues through real manager")
    check(wait(180) { manager.items.allSatisfy { !$0.status.isActive } }, "real download finishes")
    let item = manager.items.first!
    check(item.status == .completed, "saved video: \(item.detail ?? "")")
    check(item.fileURL.map(VideoCompatibility.hasNativePreview) == true, "downloaded original renders natively")
    manager.album = album
    check(manager.enqueue(source, mode: .video), "Baixar tudo accepts full album beyond 30 links")
    check(manager.items.filter { $0.status.isActive }.count == album.media.count, "every photo and video is queued")
    manager.shutdown()
    check(manager.items.allSatisfy { !$0.status.isActive }, "shutdown cancels entire queue")
}
print("RESULT: \(passed) passed")
