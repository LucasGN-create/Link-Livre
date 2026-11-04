import Foundation

struct AlbumMedia: Identifiable {
    let id: String
    let url: URL
    let isVideo: Bool
}
struct GooglePhotosAlbum {
    let source: String
    let title: String
    let media: [AlbumMedia]
    var videoCount: Int { media.filter(\.isVideo).count }

    static func recognizes(_ url: URL) -> Bool {
        let host = url.host?.lowercased()
        return host == "photos.app.goo.gl" || (host == "photos.google.com" && url.path.hasPrefix("/share/"))
    }
    static func isMediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".googleusercontent.com") && (url.absoluteString.hasSuffix("=dv") || url.absoluteString.hasSuffix("=d"))
    }
    static func parsePage(_ data: Data) throws -> (media: [AlbumMedia], next: String?, title: String?) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any], root.count > 2,
              let rows = root[1] as? [[Any]] else { throw AlbumError.changed }
        var media: [AlbumMedia] = []
        for row in rows {
            guard row.count > 1, let id = row[0] as? String,
                  let image = row[1] as? [Any], let base = image.first as? String,
                  let url = URL(string: base), url.scheme == "https",
                  url.host?.lowercased().hasSuffix(".googleusercontent.com") == true else { continue }
            let video = row.count > 9 && (row[9] as? [String: Any])?["76647426"] != nil
            guard let original = URL(string: base + (video ? "=dv" : "=d")) else { continue }
            media.append(AlbumMedia(id: id, url: original, isVideo: video))
        }
        let album = root.count > 3 ? root[3] as? [Any] : nil
        return (media, root[2] as? String, album.flatMap { $0.count > 1 ? $0[1] as? String : nil })
    }
    static func initialData(_ html: String) throws -> Data {
        let regex = try NSRegularExpression(pattern: #"AF_initDataCallback\(\{key:\s*['"]ds:1['"].*?data:(.*?),\s*sideChannel"#, options: [.dotMatchesLineSeparators])
        guard let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { throw AlbumError.changed }
        return Data(html[range].utf8)
    }
    static func rpcData(_ text: String) throws -> Data {
        for line in text.components(separatedBy: .newlines) where line.contains("wrb.fr") {
            guard let rows = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [[Any]] else { continue }
            for row in rows where row.count > 2 {
                if row[1] as? String == "snAcKc", let payload = row[2] as? String { return Data(payload.utf8) }
            }
        }
        throw AlbumError.changed
    }
    static func load(_ url: URL) async throws -> GooglePhotosAlbum {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        func fetch(_ request: URLRequest) async throws -> (Data, URL) {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, let final = http.url else { throw AlbumError.changed }
            if http.statusCode == 404 { throw AlbumError.unavailable }
            guard http.statusCode == 200 else { throw AlbumError.access }
            guard data.count <= 32_000_000 else { throw AlbumError.tooLarge }
            return (data, final)
        }
        let (html, resolved) = try await fetch(URLRequest(url: url))
        guard resolved.host == "photos.google.com", resolved.path.hasPrefix("/share/"),
              let key = URLComponents(url: resolved, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "key" })?.value else { throw AlbumError.access }
        var page = try parsePage(initialData(String(decoding: html, as: UTF8.self)))
        let title = page.title ?? "Google Fotos"
        var all: [AlbumMedia] = [], ids = Set<String>(), cursors = Set<String>()
        while true {
            try Task.checkCancellation()
            for item in page.media where ids.insert(item.id).inserted { all.append(item) }
            guard let cursor = page.next, !cursor.isEmpty else { break }
            guard all.count < 20_000, cursors.insert(cursor).inserted else { throw AlbumError.tooLarge }
            let payload: [Any] = [resolved.lastPathComponent, cursor, NSNull(), key]
            let encoded = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let envelope: [Any] = [[["snAcKc", encoded, NSNull(), "generic"]]]
            let value = String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
            var form = URLComponents(); form.queryItems = [URLQueryItem(name: "f.req", value: value)]
            var request = URLRequest(url: URL(string: "https://photos.google.com/_/PhotosUi/data/batchexecute?rpcids=snAcKc")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
            let (data, _) = try await fetch(request)
            page = try parsePage(rpcData(String(decoding: data, as: UTF8.self)))
        }
        guard !all.isEmpty else { throw AlbumError.empty }
        return GooglePhotosAlbum(source: url.absoluteString, title: title, media: all)
    }
}
private enum AlbumError: LocalizedError {
    case changed, unavailable, access, empty, tooLarge
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Álbum não encontrado. Confira se o link foi copiado inteiro."
        case .access: return "Não consegui acessar o álbum. Use um link com compartilhamento ativado."
        case .empty: return "Este álbum não tem arquivos disponíveis para baixar."
        case .tooLarge: return "Não consegui listar o álbum inteiro. Tente um álbum menor."
        case .changed: return "Não consegui ler os arquivos deste álbum. Confira o link e tente novamente."
        }
    }
}
