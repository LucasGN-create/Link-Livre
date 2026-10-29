import Foundation

enum SessionBrowser: String, CaseIterable {
    case none, chrome, firefox, safari, edge, brave
    var label: String {
        switch self {
        case .none: return "Sem conta"
        case .chrome: return "Chrome"
        case .firefox: return "Firefox"
        case .safari: return "Safari"
        case .edge: return "Edge"
        case .brave: return "Brave"
        }
    }
    var isConnected: Bool { self != .none }
    var applicationPaths: [String] {
        switch self {
        case .none: return []
        case .chrome: return ["/Applications/Google Chrome.app", "~/Applications/Google Chrome.app"]
        case .firefox: return ["/Applications/Firefox.app", "~/Applications/Firefox.app"]
        case .safari: return ["/Applications/Safari.app", "/System/Applications/Safari.app"]
        case .edge: return ["/Applications/Microsoft Edge.app", "~/Applications/Microsoft Edge.app"]
        case .brave: return ["/Applications/Brave Browser.app", "~/Applications/Brave Browser.app"]
        }
    }
}

enum DownloadIssue: String, Codable {
    case authentication, botCheck, browserAccess, blocked, unavailable, network, unsupported, storage, drm, unknown
}

enum DownloadMode: String, Codable, CaseIterable, Identifiable {
    case video, audio, file
    var id: String { rawValue }
    var label: String {
        switch self { case .video: return "Vídeo"; case .audio: return "Áudio"; case .file: return "Arquivo" }
    }
    var symbol: String {
        switch self { case .video: return "play.rectangle.fill"; case .audio: return "waveform"; case .file: return "doc.fill" }
    }
}

enum DownloadStatus: String, Codable {
    case queued, preparing, downloading, converting, completed, failed, cancelled
    var isActive: Bool { [.queued, .preparing, .downloading, .converting].contains(self) }
    var label: String {
        switch self {
        case .queued: return "Na fila"
        case .preparing: return "Preparando…"
        case .downloading: return "Baixando…"
        case .converting: return "Finalizando…"
        case .completed: return "Concluído"
        case .failed: return "Não foi possível baixar"
        case .cancelled: return "Cancelado"
        }
    }
}

struct DownloadItem: Identifiable, Codable {
    var id = UUID()
    var source: String
    var title: String
    var mode: DownloadMode
    var status: DownloadStatus = .queued
    var progress: Double? = nil
    var detail: String? = nil
    var fileURL: URL? = nil
    var createdAt = Date()
    var issue: DownloadIssue? = nil
    var quality: MediaQuality? = nil
    var requiresAccount: Bool { issue == .authentication || issue == .botCheck || issue == .browserAccess }
}
