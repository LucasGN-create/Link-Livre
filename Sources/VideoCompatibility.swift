import AVFoundation
import CoreFoundation
import Foundation

/// Metadata from the saved media, rather than the extractor's advertised formats.
struct VideoPlaybackInfo {
    var width: Int
    var height: Int
    var displayWidth: Int
    var displayHeight: Int
    var duration: Double?
    var videoCodec: String
    var audioCodec: String?
    var bitrateKbps: Double?
    var fps: Double?

    var videoTag: String
    var pixelFormat: String
    var container: String
    var hasAudio: Bool
    var colorPrimaries: String?
    var colorTransfer: String?
    var colorSpace: String?
    var colorRange: String?
    var hdrParameters: [String]

    var isHDR: Bool {
        ["smpte2084", "arib-std-b67"].contains(colorTransfer ?? "") || !hdrParameters.isEmpty
    }

    var isHighBitDepth: Bool {
        ["10", "12", "14", "16"].contains { pixelFormat.contains($0) }
    }

    static func parse(_ data: Data) throws -> VideoPlaybackInfo {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = object["streams"] as? [[String: Any]],
              let video = streams.first(where: {
                  $0["codec_type"] as? String == "video"
                      && (($0["disposition"] as? [String: Any])?["attached_pic"] as? NSNumber)?.boolValue != true
              }),
              let widthValue = positive(video["width"]), let heightValue = positive(video["height"]),
              widthValue <= 100_000, heightValue <= 100_000,
              let codec = video["codec_name"] as? String, !codec.isEmpty else {
            throw PlaybackMetadataError.invalidVideo
        }
        let width = Int(widthValue.rounded())
        let height = Int(heightValue.rounded())
        let format = object["format"] as? [String: Any] ?? [:]
        let audio = streams.first { $0["codec_type"] as? String == "audio" }
        let videoIndex = signedNumber(video["index"])
        let firstVideoFrame = (object["frames"] as? [[String: Any]])?.first(where: { frame in
            guard frame["media_type"] as? String == "video" else { return false }
            // Audio or an attached picture may be decoded before the real video.
            return videoIndex == nil || signedNumber(frame["stream_index"]) == videoIndex
        })
        // HEVC stores mastering and light-level metadata in frame SEI messages;
        // ffprobe does not always expose those values on its stream record.
        let sideData = (video["side_data_list"] as? [[String: Any]] ?? [])
            + (firstVideoFrame?["side_data_list"] as? [[String: Any]] ?? [])
        let rotation = sideData.compactMap { signedNumber($0["rotation"]) }.first
            ?? signedNumber((video["tags"] as? [String: Any])?["rotate"]) ?? 0
        let quarterTurns = Int((rotation / 90).rounded())
        let swapped = abs(quarterTurns) % 2 == 1
        let totalRate = positive(format["bit_rate"])
            ?? (positive(video["bit_rate"]).map { $0 + (positive(audio?["bit_rate"]) ?? 0) })
        var hdrParameters: [String] = []
        if let mastering = sideData.first(where: { $0["side_data_type"] as? String == "Mastering display metadata" }) {
            func scaled(_ key: String, _ scale: Double) -> Int? {
                guard let value = rational(mastering[key]), value >= 0, value * scale <= Double(Int32.max) else { return nil }
                return Int((value * scale).rounded())
            }
            if let gx = scaled("green_x", 50_000), let gy = scaled("green_y", 50_000),
               let bx = scaled("blue_x", 50_000), let by = scaled("blue_y", 50_000),
               let rx = scaled("red_x", 50_000), let ry = scaled("red_y", 50_000),
               let wx = scaled("white_point_x", 50_000), let wy = scaled("white_point_y", 50_000),
               let maxL = scaled("max_luminance", 10_000), let minL = scaled("min_luminance", 10_000) {
                hdrParameters.append("master-display=G(\(gx),\(gy))B(\(bx),\(by))R(\(rx),\(ry))WP(\(wx),\(wy))L(\(maxL),\(minL))")
            }
        }
        if let light = sideData.first(where: { $0["side_data_type"] as? String == "Content light level metadata" }),
           let maximum = positive(light["max_content"]), let average = positive(light["max_average"]) {
            hdrParameters.append("max-cll=\(Int(maximum)),\(Int(average))")
        }
        return VideoPlaybackInfo(width: width, height: height,
            displayWidth: swapped ? height : width, displayHeight: swapped ? width : height,
            duration: positive(video["duration"]) ?? positive(format["duration"]),
            videoCodec: codec.lowercased(), audioCodec: (audio?["codec_name"] as? String)?.lowercased(),
            bitrateKbps: totalRate.map { $0 / 1000 },
            fps: rational(video["avg_frame_rate"]).flatMap { $0 > 0 ? $0 : nil }
                ?? rational(video["r_frame_rate"]).flatMap { $0 > 0 ? $0 : nil },
            videoTag: (video["codec_tag_string"] as? String ?? "").lowercased(),
            pixelFormat: (video["pix_fmt"] as? String ?? "").lowercased(),
            container: (format["format_name"] as? String ?? "").lowercased(),
            hasAudio: audio != nil,
            colorPrimaries: known(video["color_primaries"]), colorTransfer: known(video["color_transfer"]),
            colorSpace: known(video["color_space"]), colorRange: known(video["color_range"]),
            hdrParameters: hdrParameters)
    }

    private static func known(_ value: Any?) -> String? {
        guard let text = value as? String, !["", "unknown", "unspecified", "reserved"].contains(text) else { return nil }
        return text
    }

    private static func signedNumber(_ value: Any?) -> Double? {
        let result: Double?
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            result = number.doubleValue
        } else if let string = value as? String { result = Double(string) }
        else { result = nil }
        guard let result, result.isFinite else { return nil }
        return result
    }

    private static func positive(_ value: Any?) -> Double? {
        guard let value = signedNumber(value), value > 0 else { return nil }
        return value
    }

    private static func rational(_ value: Any?) -> Double? {
        if let number = signedNumber(value) { return number }
        guard let string = value as? String else { return nil }
        let parts = string.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 else { return nil }
        let result = numerator / denominator
        return result.isFinite ? result : nil
    }
}

enum VideoConversionEngine {
    case hardware
    case software
}

enum VideoCompatibility {
    static func probeArguments(for file: URL) -> [String] {
        // Sample only the opening keyframe metadata, retaining every stream so
        // audio is still detected. One decoder thread bounds the cost for 8K.
        ["-v", "error", "-threads", "1", "-skip_frame", "nokey", "-read_intervals", "%+0.1",
            "-show_frames", "-show_entries", "frame=media_type,stream_index:frame_side_data",
            "-show_streams", "-show_format", "-of", "json", file.path]
    }

    /// Nil means that the native-compatible codecs and MP4 sample entries can be retained.
    /// Conversion never scales or changes FPS; portrait metadata is applied to the pixels
    /// by FFmpeg's normal autorotation when encoding, and retained on stream copies.
    static func conversionArguments(from file: URL, to output: URL, info: VideoPlaybackInfo,
                                    engine: VideoConversionEngine = .hardware) -> [String]? {
        let copyVideo = compatibleVideoPixels(info)
        let correctVideoTag = info.videoCodec == "h264" ? info.videoTag == "avc1" : info.videoTag == "hvc1"
        let copyAudio = !info.hasAudio || ["aac", "alac"].contains(info.audioCodec ?? "")
        let mp4 = info.container.split(separator: ",").contains("mp4")
        if copyVideo && correctVideoTag && copyAudio && mp4 { return nil }

        var arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", file.path,
            "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "0"]
        if copyVideo {
            arguments += ["-c:v", "copy", "-tag:v", info.videoCodec == "hevc" ? "hvc1" : "avc1"]
        } else {
            let large = max(info.displayWidth, info.displayHeight) > 4096 || min(info.displayWidth, info.displayHeight) > 2160
            let hevc = large || info.isHighBitDepth || info.isHDR
            let tenBit = info.isHighBitDepth || info.isHDR
            switch engine {
            case .hardware:
                // Require the Mac's media encoder. A rejected hardware session must be
                // retried explicitly by the caller, rather than quietly using the CPU.
                // VideoToolbox's qscale runs from 0 to 100, with higher values better.
                arguments += ["-c:v", hevc ? "hevc_videotoolbox" : "h264_videotoolbox",
                    "-allow_sw", "0", "-q:v", "80", "-prio_speed", "1", "-power_efficient", "0", "-realtime", "0",
                    "-pix_fmt", tenBit ? "p010le" : "yuv420p", "-tag:v", hevc ? "hvc1" : "avc1"]
            case .software:
                if hevc {
                    // Each 8K reference frame is large. Bound parallel frame work in
                    // the fallback while allowing more CPU work than the old limit.
                    let workers = min(max(ProcessInfo.processInfo.activeProcessorCount, 1), large ? 4 : 8)
                    var parameters = ["pools=\(workers)", "frame-threads=2", "log-level=error"] + info.hdrParameters
                    if info.isHDR { parameters.append("hdr-opt=1") }
                    arguments += ["-c:v", "libx265", "-preset", "fast", "-crf", "18", "-threads", String(workers),
                        "-x265-params", parameters.joined(separator: ":"),
                        "-pix_fmt", tenBit ? "yuv420p10le" : "yuv420p", "-tag:v", "hvc1"]
                } else {
                    arguments += ["-c:v", "libx264", "-preset", "fast", "-crf", "18", "-threads", "0",
                        "-pix_fmt", "yuv420p", "-tag:v", "avc1"]
                }
            }
            arguments += ["-fps_mode", "passthrough", "-metadata:s:v:0", "rotate=0"]
            for (flag, value) in [("-color_primaries", info.colorPrimaries), ("-color_trc", info.colorTransfer),
                                  ("-colorspace", info.colorSpace), ("-color_range", info.colorRange)] {
                if let value { arguments += [flag, value] }
            }
        }
        if info.hasAudio {
            arguments += copyAudio ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        }
        arguments += ["-movflags", "+faststart+write_colr", "-progress", "pipe:1", "-nostats", "-f", "mp4", output.path]
        return arguments
    }

    static func usesHardwareEncoder(_ arguments: [String]) -> Bool {
        guard let codec = arguments.firstIndex(of: "-c:v"), arguments.indices.contains(codec + 1) else { return false }
        return ["h264_videotoolbox", "hevc_videotoolbox"].contains(arguments[codec + 1])
    }

    static func outputMatches(_ output: VideoPlaybackInfo, source: VideoPlaybackInfo) -> Bool {
        guard output.displayWidth == source.displayWidth, output.displayHeight == source.displayHeight,
              !source.hasAudio || output.hasAudio, compatibleVideoPixels(output),
              output.videoTag == (output.videoCodec == "h264" ? "avc1" : "hvc1"),
              !output.hasAudio || ["aac", "alac"].contains(output.audioCodec ?? ""),
              !source.isHighBitDepth || output.isHighBitDepth,
              !source.isHDR || output.isHDR,
              source.hdrParameters.allSatisfy({ output.hdrParameters.contains($0) }) else { return false }
        for (original, converted) in [(source.colorPrimaries, output.colorPrimaries),
                                      (source.colorTransfer, output.colorTransfer),
                                      (source.colorSpace, output.colorSpace),
                                      (source.colorRange, output.colorRange)] {
            if let original, original != converted { return false }
        }
        if let originalDuration = source.duration {
            guard let duration = output.duration,
                  abs(duration - originalDuration) <= max(0.5, originalDuration * 0.01) else { return false }
        }
        if let originalFPS = source.fps {
            guard let fps = output.fps,
                  abs(fps - originalFPS) <= max(0.1, originalFPS * 0.01) else { return false }
        }
        return true
    }

    /// Run off the main thread: a successful container probe does not prove that
    /// AVFoundation, QuickTime and Quick Look can actually decode a video frame.
    static func hasNativePreview(_ file: URL) -> Bool {
        autoreleasepool {
            let asset = AVURLAsset(url: file)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 256, height: 256)
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            do {
                _ = try generator.copyCGImage(at: .zero, actualTime: nil)
                return true
            } catch { return false }
        }
    }

    private static func compatibleVideoPixels(_ info: VideoPlaybackInfo) -> Bool {
        switch info.videoCodec {
        case "h264": return ["yuv420p", "yuvj420p"].contains(info.pixelFormat) && !info.isHDR
        case "hevc": return ["yuv420p", "yuvj420p", "yuv420p10le"].contains(info.pixelFormat)
        default: return false
        }
    }
}

private enum PlaybackMetadataError: LocalizedError {
    case invalidVideo
    var errorDescription: String? { "Não consegui verificar o vídeo baixado." }
}
