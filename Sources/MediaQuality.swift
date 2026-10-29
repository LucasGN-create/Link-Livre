import Foundation
import CoreFoundation

/// A source quality, independent of the container used for the saved file.
struct MediaQuality: Identifiable, Codable, Equatable {
    var id: String
    var label: String
    var detail: String?
    var selector: String
    var height: Int?
    var width: Int?
    var bitrateKbps: Double?
    var fps: Double?

    static func automatic(for mode: DownloadMode) -> MediaQuality {
        MediaQuality(id: "best", label: mode == .file ? "Original" : "Máxima disponível",
                     detail: nil, selector: mode == .audio ? "ba/b" : "bv*+ba/b/bv*",
                     height: nil, width: nil, bitrateKbps: nil, fps: nil)
    }
}

struct MediaPreview {
    var source: String
    var title: String
    var videoOptions: [MediaQuality]
    var audioOptions: [MediaQuality]

    static func parse(_ data: Data, source: String) throws -> MediaPreview {
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QualityMetadataError.invalidObject
        }
        // An explicitly empty list means that the extractor found no playable
        // formats. Only a missing list permits the single-file metadata fallback.
        let formats: [QualityFormat]
        if let list = info["formats"] as? [[String: Any]] {
            formats = list.compactMap { QualityFormat($0, requiresURL: true) }
        } else if info["formats"] == nil || info["formats"] is NSNull {
            formats = QualityFormat(info, requiresURL: false).map { [$0] } ?? []
        } else {
            formats = []
        }
        let videoFormats = formats.filter(\.hasVideo).sorted(by: QualityFormat.betterVideo)
        let audioOnly = formats.filter { $0.hasAudio && !$0.hasVideo }
        let audioFormats = (audioOnly.isEmpty ? formats.filter(\.hasAudio) : audioOnly)
            .sorted(by: QualityFormat.betterAudio)
        let separateAudio = audioOnly.sorted(by: QualityFormat.betterAudio).first

        var videoOptions = [MediaQuality.automatic(for: .video)]
        if let best = videoFormats.first {
            var automatic = best.videoQuality(audio: separateAudio)
            automatic.id = "best"
            automatic.label = best.resolution.map { "Máxima · \($0)p" } ?? "Máxima disponível"
            automatic.selector = "bv*+ba/b/bv*"
            videoOptions[0] = automatic
            var seenResolutions = Set<Int>()
            for format in videoFormats {
                guard let resolution = format.resolution,
                      seenResolutions.insert(resolution).inserted else { continue }
                videoOptions.append(format.videoQuality(audio: separateAudio))
            }
        }
        var audioOptions = [MediaQuality.automatic(for: .audio)]
        if let best = audioFormats.first {
            let bitrate = best.audioBitrate
            audioOptions[0].bitrateKbps = bitrate
            // This is the source stream bitrate, never the MP3 conversion rate.
            audioOptions[0].detail = bitrate.map { "Fonte · ≈ \(QualityFormat.bitrateText($0))" }
        }
        let title = [info["title"], info["fulltitle"]].compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Mídia"
        return MediaPreview(source: source, title: title,
                            videoOptions: videoOptions, audioOptions: audioOptions)
    }
}

private enum QualityMetadataError: LocalizedError {
    case invalidObject
    var errorDescription: String? { "Não foi possível ler as qualidades deste link." }
}

private struct QualityFormat {
    let width: Int?
    let height: Int?
    let fps: Double?
    let tbr: Double?
    let vbr: Double?
    let abr: Double?
    let hasVideo: Bool
    let hasAudio: Bool

    init?(_ value: [String: Any], requiresURL: Bool) {
        if let drm = value["has_drm"] as? Bool, drm { return nil }
        if let drm = value["has_drm"] as? String,
           ["true", "yes", "1"].contains(drm.lowercased()) { return nil }
        let proto = (value["protocol"] as? String ?? "").lowercased()
        let ext = (value["ext"] as? String ?? "").lowercased()
        let note = (value["format_note"] as? String ?? "").lowercased()
        let vcodec = (value["vcodec"] as? String)?.lowercased()
        let acodec = (value["acodec"] as? String)?.lowercased()
        if proto == "mhtml" || vcodec == "images"
            || ["mhtml", "jpg", "jpeg", "png", "webp", "gif"].contains(ext)
            || note.contains("storyboard") || note.contains("unavailable") { return nil }
        if requiresURL {
            guard let url = value["url"] as? String,
                  !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        }
        width = Self.dimension(value["width"])
        height = Self.dimension(value["height"])
        fps = Self.number(value["fps"])
        tbr = Self.number(value["tbr"])
        vbr = Self.number(value["vbr"])
        abr = Self.number(value["abr"])
        // A codec explicitly set to "none" takes precedence over dimensions
        // carried by storyboard or audio-only entries.
        hasVideo = vcodec.map { $0 != "none" && !$0.isEmpty }
            ?? (width != nil || height != nil || vbr != nil)
        hasAudio = acodec.map { $0 != "none" && !$0.isEmpty }
            ?? (abr != nil || ["m4a", "aac", "mp3", "opus", "ogg", "flac", "wav"].contains(ext))
        if !hasVideo && !hasAudio { return nil }
    }

    /// yt-dlp's `res` sort uses the smaller dimension, including portrait video.
    var resolution: Int? {
        if let width, let height { return min(width, height) }
        return height ?? width
    }
    var sortBitrate: Double { tbr ?? vbr ?? abr ?? 0 }
    var audioBitrate: Double? { abr ?? (hasVideo ? nil : tbr) }

    static func betterVideo(_ lhs: QualityFormat, _ rhs: QualityFormat) -> Bool {
        if lhs.resolution != rhs.resolution { return (lhs.resolution ?? 0) > (rhs.resolution ?? 0) }
        if lhs.fps != rhs.fps { return (lhs.fps ?? 0) > (rhs.fps ?? 0) }
        if lhs.sortBitrate != rhs.sortBitrate { return lhs.sortBitrate > rhs.sortBitrate }
        return (lhs.width ?? 0) * (lhs.height ?? 0) > (rhs.width ?? 0) * (rhs.height ?? 0)
    }

    static func betterAudio(_ lhs: QualityFormat, _ rhs: QualityFormat) -> Bool {
        (lhs.audioBitrate ?? 0) > (rhs.audioBitrate ?? 0)
    }

    func videoQuality(audio: QualityFormat?) -> MediaQuality {
        var parts: [String] = []
        if let width, let height { parts.append("\(width) × \(height)") }
        if let fps { parts.append("\(Self.decimalText(fps)) fps") }
        let rate: Double?
        let rateKind: String
        if hasAudio {
            if let tbr {
                rate = tbr; rateKind = "total"
            } else if let vbr, let abr {
                rate = vbr + abr; rateKind = "total"
            } else {
                rate = vbr; rateKind = "vídeo"
            }
        } else if let videoRate = vbr ?? tbr {
            if let audioRate = audio?.audioBitrate {
                rate = videoRate + audioRate; rateKind = "total"
            } else {
                rate = videoRate; rateKind = "vídeo"
            }
        } else {
            rate = nil; rateKind = ""
        }
        if let rate { parts.append("≈ \(Self.bitrateText(rate)) \(rateKind)") }
        var constraints = ""
        if let width { constraints += "[width=\(width)]" }
        if let height { constraints += "[height=\(height)]" }
        let tier = resolution.map { "\($0)p" } ?? "Original"
        let suffix: String
        switch resolution {
        case 4320: suffix = " · 8K"
        case 2160: suffix = " · 4K"
        case 1440: suffix = " · QHD"
        case 1080: suffix = " · Full HD"
        case 720: suffix = " · HD"
        default: suffix = ""
        }
        // No unrestricted fallback: an explicit resolution must never silently
        // download a higher resolution when the chosen one becomes unavailable.
        let selector = "bv*\(constraints)+ba/b\(constraints)/bv*\(constraints)"
        return MediaQuality(id: "video-\(width ?? 0)x\(height ?? 0)", label: tier + suffix,
                            detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                            selector: selector, height: height, width: width,
                            bitrateKbps: rate, fps: fps)
    }

    static func number(_ value: Any?) -> Double? {
        let result: Double?
        if let number = value as? NSNumber {
            // JSON booleans bridge to NSNumber too; they are not bitrates.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            result = number.doubleValue
        } else if let text = value as? String {
            result = Double(text)
        } else {
            result = nil
        }
        guard let result, result.isFinite, result > 0 else { return nil }
        return result
    }

    static func dimension(_ value: Any?) -> Int? {
        guard let number = number(value), number <= 100_000 else { return nil }
        return Int(number.rounded())
    }

    static func bitrateText(_ value: Double) -> String {
        value >= 1000 ? "\(decimalText(value / 1000)) Mb/s" : "\(decimalText(value)) kb/s"
    }

    static func decimalText(_ value: Double) -> String {
        let format = NumberFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.usesGroupingSeparator = false
        format.maximumFractionDigits = 1
        format.minimumFractionDigits = 0
        return format.string(from: NSNumber(value: value)) ?? String(value)
    }
}
