import AppKit
import Combine
import Foundation

final class DownloadManager: ObservableObject {
    @Published var items: [DownloadItem] = []
    @Published var destination: URL
    @Published var inputError: String?
    @Published var engineReady = false
    @Published var sessionBrowser: SessionBrowser
    @Published var album: GooglePhotosAlbum?
    private var albumTask: Task<Void, Never>?
    @Published var preview: MediaPreview?
    @Published var isInspecting = false
    @Published var previewError: String?
    @Published var selectedQualityID = "best"

    private let resources: URL
    private let storage: URL
    private var activeID: UUID?
    private var activeCancelled = false
    private var retryAfterCancellation = false
    private var activeProcess: Process?
    private var directTransfer: DirectTransfer?
    private var workingDirectory: URL?
    private var lastOutput = ""
    private var reportedFiles: [URL] = []
    private var shuttingDown = false
    private var watchdog: DispatchWorkItem?
    private var anonymousRetries = 0
    private var attemptBrowser: SessionBrowser = .none
    private var inspectionWork: DispatchWorkItem?
    private var inspectionTimeout: DispatchWorkItem?
    private var inspectionProcess: Process?
    private var inspectionToken = UUID()
    private var inspectionText = ""
    private var inspectionMode: DownloadMode = .video

    init(resources: URL? = nil, storage: URL? = nil, destination: URL? = nil, browser: SessionBrowser? = nil) {
        self.resources = resources ?? Bundle.main.resourceURL!
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.storage = storage ?? support.appendingPathComponent("Link Livre", isDirectory: true)
        self.sessionBrowser = browser ?? SessionBrowser(rawValue: UserDefaults.standard.string(forKey: "LinkLivre.sessionBrowser") ?? "none") ?? .none
        let preferred = UserDefaults.standard.string(forKey: "LinkLivre.destination")
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        self.destination = destination ?? preferred.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? downloads.appendingPathComponent("Link Livre", isDirectory: true)
        engineReady = ["yt-dlp", "ffmpeg", "ffprobe", "deno"].allSatisfy {
            FileManager.default.isExecutableFile(atPath: self.resources.appendingPathComponent("tools/\($0)").path)
        }
        loadHistory()
    }

    static func normalizedURL(_ input: String) -> URL? {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= 8192, !clean.contains(where: { $0.isNewline || $0 == "\0" }),
              var components = URLComponents(string: clean),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        components.scheme = scheme
        return components.url
    }

    func qualityOptions(for mode: DownloadMode) -> [MediaQuality] {
        guard let preview, inspectionMode == mode else { return [.automatic(for: mode)] }
        return mode == .audio ? preview.audioOptions : preview.videoOptions
    }

    func selectedQuality(for mode: DownloadMode) -> MediaQuality {
        let options = qualityOptions(for: mode)
        return options.first { $0.id == selectedQualityID } ?? options.first ?? .automatic(for: mode)
    }

    func inspect(_ text: String, mode: DownloadMode) {
        albumTask?.cancel()
        albumTask = nil
        album = nil
        inspectionWork?.cancel()
        inspectionTimeout?.cancel()
        if let process = inspectionProcess { Self.terminateTree(process) }
        inspectionProcess = nil
        inspectionToken = UUID()
        let token = inspectionToken
        inspectionText = text
        inspectionMode = mode
        preview = nil
        previewError = nil
        selectedQualityID = "best"
        isInspecting = false
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !shuttingDown, lines.count == 1, let url = Self.normalizedURL(lines[0]), GooglePhotosAlbum.recognizes(url) {
            isInspecting = true
            albumTask = Task { @MainActor [weak self] in
                do {
                    let result = try await GooglePhotosAlbum.load(url)
                    guard let self, self.inspectionToken == token, !Task.isCancelled else { return }
                    self.album = result
                    self.isInspecting = false
                } catch {
                    guard let self, self.inspectionToken == token, !Task.isCancelled else { return }
                    self.isInspecting = false
                    self.previewError = error.localizedDescription
                }
            }
            return
        }
        guard !shuttingDown, mode != .file, engineReady,
              lines.count == 1, let url = Self.normalizedURL(lines[0]) else { return }
        isInspecting = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.inspectionToken == token, !self.shuttingDown else { return }
            self.startInspection(url, mode: mode, token: token)
        }
        inspectionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func startInspection(_ url: URL, mode: DownloadMode, token: UUID) {
        let process = Process()
        let pipe = Pipe()
        let tools = resources.appendingPathComponent("tools", isDirectory: true)
        process.executableURL = tools.appendingPathComponent("yt-dlp")
        var args = ["--ignore-config", "--no-playlist", "--no-colors", "--no-warnings", "--skip-download", "--dump-single-json", "--socket-timeout", "15", "--retries", "1", "--extractor-retries", "1", "--ffmpeg-location", tools.path, "--js-runtimes", "deno:\(tools.appendingPathComponent("deno").path)", "-f", MediaQuality.automatic(for: mode).selector, "-S", mode == .audio ? "abr" : "res,fps,br", "--format-sort-force"]
        if sessionBrowser.isConnected { args += ["--cookies-from-browser", sessionBrowser.rawValue] }
        process.arguments = args + ["--", url.absoluteString]
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        inspectionProcess = process
        do { try process.run() }
        catch {
            inspectionProcess = nil
            isInspecting = false
            previewError = "As opções aparecerão ao iniciar o download."
            return
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.inspectionToken == token, self.isInspecting else { return }
            Self.terminateTree(process)
            self.isInspecting = false
            self.previewError = "A consulta demorou. Você pode baixar na maior qualidade."
        }
        inspectionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var output = Data()
            var tooLarge = false
            while let data = try? pipe.fileHandleForReading.read(upToCount: 65_536), !data.isEmpty {
                if output.count + data.count <= 32_000_000 { output.append(data) }
                else { tooLarge = true }
            }
            process.waitUntilExit()
            let code = process.terminationStatus
            var result: MediaPreview?
            if code == 0 && !tooLarge {
                for line in output.split(separator: 10).reversed() {
                    if let parsed = try? MediaPreview.parse(Data(line), source: url.absoluteString) {
                        result = parsed
                        break
                    }
                }
            }
            let parsed = result
            DispatchQueue.main.async { [weak self] in
                guard let self, self.inspectionToken == token, !self.shuttingDown else { return }
                self.inspectionProcess = nil
                self.inspectionTimeout?.cancel()
                guard self.isInspecting else { return }
                self.isInspecting = false
                self.preview = parsed
                self.previewError = parsed == nil ? "Não consegui consultar as opções. O download usará a maior qualidade disponível." : nil
            }
        }
    }

    @discardableResult
    func enqueue(_ text: String, mode: DownloadMode, qualityID: String = "best") -> Bool {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { inputError = "Cole um link para começar."; return false }
        if lines.count == 1, let url = Self.normalizedURL(lines[0]), GooglePhotosAlbum.recognizes(url) {
            guard !shuttingDown, let album, album.source == url.absoluteString else {
                inputError = isInspecting ? "Aguarde a leitura do álbum." : previewError ?? "Cole o link novamente para consultar o álbum."
                return false
            }
            guard engineReady || mode == .file else { inputError = "Abra a cópia completa do Link Livre."; return false }
            let media = album.media.filter { mode != .audio || $0.isVideo }
            guard !media.isEmpty else { inputError = "Este álbum não tem vídeos para extrair áudio."; return false }
            inputError = nil
            for (index, entry) in media.enumerated() {
                let selectedMode: DownloadMode = entry.isVideo ? mode : .file
                if items.contains(where: { $0.source == entry.url.absoluteString && $0.mode == selectedMode && $0.status.isActive }) { continue }
                let item = DownloadItem(source: entry.url.absoluteString,
                    title: "\(album.title) · \(index + 1)", mode: selectedMode)
                items.insert(item, at: 0)
            }
            saveHistory(); startNext(); return true
        }
        guard lines.count <= 30 else { inputError = "Adicione até 30 links de cada vez."; return false }
        let urls = lines.compactMap(Self.normalizedURL)
        guard urls.count == lines.count else { inputError = "Use links completos, começando com https:// ou http://."; return false }
        guard engineReady || mode == .file else { inputError = "As ferramentas do app não foram encontradas. Abra a cópia completa do Link Livre."; return false }
        guard !shuttingDown else { return false }
        inputError = nil
        for url in urls {
            if items.contains(where: { $0.source == url.absoluteString && $0.mode == mode && $0.status.isActive }) { continue }
            let host = url.host ?? "Download"
            let title = url.lastPathComponent.isEmpty ? host : url.lastPathComponent.removingPercentEncoding ?? host
            var item = DownloadItem(source: url.absoluteString, title: title, mode: mode)
            if mode != .file {
                item.quality = urls.count == 1 && preview?.source == url.absoluteString
                    ? qualityOptions(for: mode).first { $0.id == qualityID } ?? .automatic(for: mode)
                    : .automatic(for: mode)
            }
            items.insert(item, at: 0)
        }
        saveHistory()
        startNext()
        return true
    }

    func cancel(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status.isActive else { return }
        items[index].status = .cancelled
        items[index].detail = nil
        items[index].progress = nil
        if activeID == id {
            activeCancelled = true
            watchdog?.cancel()
            if let task = activeProcess { Self.terminateTree(task) }
            directTransfer?.cancel()
        }
        saveHistory()
    }

    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].status.isActive else { return }
        guard engineReady || items[index].mode == .file else { inputError = "Abra a cópia completa do Link Livre."; return }
        if activeID == id {
            // Let the cancelled process finish before starting a fresh attempt.
            retryAfterCancellation = true
            return
        }
        items[index].status = .queued
        items[index].detail = nil
        items[index].progress = nil
        items[index].fileURL = nil
        items[index].issue = nil
        saveHistory()
        startNext()
    }

    func reveal(_ item: DownloadItem) {
        guard let file = item.fileURL, FileManager.default.fileExists(atPath: file.path) else {
            inputError = "O arquivo foi movido ou removido da pasta de downloads."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    func openFolder() {
        do { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true) }
        catch { inputError = "Não consegui abrir essa pasta. Escolha outra pasta."; return }
        NSWorkspace.shared.open(destination)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destination
        panel.prompt = "Escolher pasta"
        if panel.runModal() == .OK, let url = panel.url {
            destination = url
            UserDefaults.standard.set(url.path, forKey: "LinkLivre.destination")
        }
    }

    func removeFinished() {
        items.removeAll { !$0.status.isActive }
        saveHistory()
    }

    func connectAccount(for id: UUID? = nil) {
        let installed = SessionBrowser.allCases.filter { browser in
            browser.isConnected && browser.applicationPaths.contains {
                FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath)
            }
        }
        let choices = installed.isEmpty ? SessionBrowser.allCases.filter(\.isConnected) : installed
        let alert = NSAlert()
        alert.messageText = "Usar sua conta do navegador?"
        alert.informativeText = "O Link Livre lerá os cookies de login do navegador escolhido. Eles serão usados nos sites correspondentes para autorizar seus downloads."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 290, height: 28))
        choices.forEach { picker.addItem(withTitle: $0.label) }
        picker.selectItem(at: choices.firstIndex(of: sessionBrowser) ?? choices.firstIndex(of: .chrome) ?? 0)
        alert.accessoryView = picker
        alert.addButton(withTitle: "Conectar")
        alert.addButton(withTitle: "Cancelar")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        sessionBrowser = choices[picker.indexOfSelectedItem]
        UserDefaults.standard.set(sessionBrowser.rawValue, forKey: "LinkLivre.sessionBrowser")
        if !inspectionText.isEmpty { inspect(inspectionText, mode: inspectionMode) }
        if let id { retry(id) }
    }

    func disconnectAccount() {
        sessionBrowser = .none
        UserDefaults.standard.removeObject(forKey: "LinkLivre.sessionBrowser")
        if !inspectionText.isEmpty { inspect(inspectionText, mode: inspectionMode) }
    }

    func shutdown() {
        shuttingDown = true
        albumTask?.cancel()
        inspectionToken = UUID()
        inspectionWork?.cancel()
        inspectionTimeout?.cancel()
        if let process = inspectionProcess { Self.terminateTree(process) }
        inspectionProcess = nil
        isInspecting = false
        watchdog?.cancel()
        for index in items.indices where items[index].status.isActive {
            items[index].status = .cancelled
            items[index].detail = nil
            items[index].progress = nil
        }
        if let task = activeProcess { Self.terminateTree(task) }
        directTransfer?.cancel()
        if let directory = workingDirectory { try? FileManager.default.removeItem(at: directory) }
        saveHistory()
    }

    private func startNext() {
        guard activeID == nil, !shuttingDown, let item = items.reversed().first(where: { $0.status == .queued }) else { return }
        activeID = item.id
        activeCancelled = false
        retryAfterCancellation = false
        lastOutput = ""
        reportedFiles = []
        anonymousRetries = 0
        attemptBrowser = sessionBrowser
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let directory = destination.appendingPathComponent(".linklivre-\(item.id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            workingDirectory = directory
            mutate(item.id) { $0.status = .preparing; $0.detail = nil }
            if item.mode == .file || (item.mode == .video && URL(string: item.source).map(GooglePhotosAlbum.isMediaURL) == true) { startDirect(item, directory: directory) }
            else { startExtractor(item, directory: directory) }
        } catch {
            finish(item.id, error: "Não consegui salvar nessa pasta. Escolha outra pasta.")
        }
    }

    private func startExtractor(_ item: DownloadItem, directory: URL) {
        let process = Process()
        let pipe = Pipe()
        let tools = resources.appendingPathComponent("tools", isDirectory: true)
        process.executableURL = tools.appendingPathComponent("yt-dlp")
        var args = ["--ignore-config", "--no-playlist", "--no-colors", "--newline", "--progress", "--progress-delta", "0.25", "--no-warnings", "--no-simulate", "--socket-timeout", "25", "--retries", "3", "--fragment-retries", "3", "--ffmpeg-location", tools.path, "--js-runtimes", "deno:\(tools.appendingPathComponent("deno").path)", "--no-mtime", "--windows-filenames", "--trim-filenames", "180", "--print", "before_dl:LL_TITLE:%(title)j", "--print", "after_move:LL_FILE:%(filepath)j", "--progress-template", "download:LL_PROGRESS:%(progress)j", "--progress-template", "postprocess:LL_POST:%(progress.status)s", "-o", directory.appendingPathComponent("%(title).150B [%(id)s].%(ext)s").path]
        args += ["--print", "before_dl:LL_MEDIA:%(.{width,height,tbr,vbr,abr,fps,vcodec,acodec,format_id})j"]
        if item.mode == .audio {
            args += ["-f", item.quality?.selector ?? "ba/b", "-S", "abr", "--format-sort-force", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
        } else {
            args += ["-f", item.quality?.selector ?? "bv*+ba/b/bv*", "-S", "res,fps,br", "--format-sort-force", "--merge-output-format", "mp4", "--remux-video", "mp4"]
        }
        if attemptBrowser.isConnected {
            // Never export browser cookies to disk. yt-dlp reads them only after opt-in.
            args += ["--cookies-from-browser", attemptBrowser.rawValue]
        }
        args += ["--", item.source]
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["PYTHONUNBUFFERED"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.currentDirectoryURL = directory
        activeProcess = process
        do { try process.run() }
        catch { activeProcess = nil; finish(item.id, error: "Não consegui iniciar o download. Feche e abra o app novamente."); return }
        resetWatchdog(item.id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            while let data = try? pipe.fileHandleForReading.read(upToCount: 8192), !data.isEmpty {
                buffer.append(data)
                while let range = buffer.firstRange(of: Data([10])) {
                    let line = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                    buffer.removeSubrange(..<range.upperBound)
                    DispatchQueue.main.async { self?.consume(line, id: item.id) }
                }
                if buffer.count > 1_000_000 { buffer.removeAll() }
            }
            if !buffer.isEmpty {
                let line = String(decoding: buffer, as: UTF8.self)
                DispatchQueue.main.async { self?.consume(line, id: item.id) }
            }
            process.waitUntilExit()
            let code = process.terminationStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeID == item.id else { return }
                self.activeProcess = nil
                self.watchdog?.cancel()
                if self.isCancelled(item.id) {
                    self.finish(item.id, error: nil)
                } else if code == 0 {
                    self.completeDownload(item.id)
                } else if self.lastOutput.lowercased().contains("unsupported url") {
                    self.startDirect(item, directory: directory)
                } else {
                    let issue = Self.classifyError(self.lastOutput)
                    if !self.attemptBrowser.isConnected && issue == .botCheck && self.anonymousRetries == 0 {
                        // A transient site check must not be presented as private content.
                        self.anonymousRetries += 1
                        self.lastOutput = ""
                        self.reportedFiles = []
                        self.mutate(item.id) { $0.status = .preparing; $0.progress = nil; $0.detail = nil }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                            guard let self, self.activeID == item.id else { return }
                            if self.isCancelled(item.id) {
                                self.finish(item.id, error: nil)
                            } else { self.startExtractor(item, directory: directory) }
                        }
                    } else {
                        self.finish(item.id, error: Self.friendlyError(self.lastOutput), issue: issue)
                    }
                }
            }
        }
    }

    private func consume(_ line: String, id: UUID) {
        guard activeID == id, !isCancelled(id) else { return }
        resetWatchdog(id)
        if line.hasPrefix("LL_TITLE:"), let title: String = Self.parseJSON(String(line.dropFirst(9))) {
            mutate(id) { $0.title = title }
        } else if line.hasPrefix("LL_MEDIA:"), let data = String(line.dropFirst(9)).data(using: .utf8),
                  let item = items.first(where: { $0.id == id }),
                  let actual = try? MediaPreview.parse(data, source: item.source) {
            var quality = (item.mode == .audio ? actual.audioOptions : actual.videoOptions)[0]
            if let previous = item.quality, previous.id != "best" {
                quality.id = previous.id
                quality.selector = previous.selector
                quality.label = quality.label.replacingOccurrences(of: "Máxima · ", with: "")
            }
            // Some sources omit metadata until the transfer; keep the known
            // preview instead of replacing it with an empty placeholder.
            if quality.height != nil || quality.bitrateKbps != nil {
                mutate(id) { $0.quality = quality }
            }
        } else if line.hasPrefix("LL_FILE:"), let path: String = Self.parseJSON(String(line.dropFirst(8))) {
            reportedFiles.append(URL(fileURLWithPath: path))
        } else if line.hasPrefix("LL_PROGRESS:"), let progress: [String: Any] = Self.parseJSON(String(line.dropFirst(12))) {
            let status = progress["status"] as? String
            let downloaded = (progress["downloaded_bytes"] as? NSNumber)?.doubleValue ?? 0
            let total = (progress["total_bytes"] as? NSNumber)?.doubleValue ?? (progress["total_bytes_estimate"] as? NSNumber)?.doubleValue ?? 0
            let fraction: Double? = total > 0 ? min(1, max(0, downloaded / total)) : nil
            var details: [String] = []
            if let speed = (progress["speed"] as? NSNumber)?.doubleValue, speed > 0 {
                details.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
            }
            if let eta = (progress["eta"] as? NSNumber)?.intValue, eta > 0 {
                details.append(eta < 60 ? "\(eta)s" : "\(eta / 60)min")
            }
            mutate(id) {
                $0.status = status == "finished" ? .converting : .downloading
                $0.progress = status == "finished" ? nil : fraction
                $0.detail = details.isEmpty ? nil : details.joined(separator: " · ")
            }
        } else if line.hasPrefix("LL_POST:") {
            mutate(id) { $0.status = .converting; $0.progress = nil; $0.detail = nil }
        } else {
            lastOutput = String((lastOutput + "\n" + line).suffix(8000))
        }
    }

    private static func parseJSON<T>(_ text: String) -> T? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? T
    }

    private func startDirect(_ item: DownloadItem, directory: URL) {
        guard !isCancelled(item.id) else { finish(item.id, error: nil); return }
        mutate(item.id) { $0.status = .downloading; $0.progress = nil; $0.detail = nil }
        let transfer = DirectTransfer(url: URL(string: item.source)!, directory: directory, allowHTML: item.mode == .file && !GooglePhotosAlbum.isMediaURL(URL(string: item.source)!), progress: { [weak self] received, total in
            DispatchQueue.main.async {
                guard let self, self.activeID == item.id, !self.isCancelled(item.id) else { return }
                self.mutate(item.id) { $0.progress = total > 0 ? Double(received) / Double(total) : nil }
            }
        }, completion: { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.activeID == item.id else { return }
                self.directTransfer = nil
                if self.isCancelled(item.id) { self.finish(item.id, error: nil); return }
                switch result {
                case .success(let url):
                    self.reportedFiles = [url]
                    self.mutate(item.id) { $0.title = url.deletingPathExtension().lastPathComponent }
                    self.completeDownload(item.id)
                case .failure(let error): self.finish(item.id, error: Self.friendlyError(error.localizedDescription), issue: Self.classifyError(error.localizedDescription))
                }
            }
        })
        directTransfer = transfer
        transfer.start()
    }

    private func resetWatchdog(_ id: UUID) {
        watchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeID == id, let process = self.activeProcess, process.isRunning else { return }
            self.lastOutput += "\nConnection timed out."
            Self.terminateTree(process)
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: work)
    }

    private func completeDownload(_ id: UUID) {
        guard activeID == id, !shuttingDown,
              let item = items.first(where: { $0.id == id }) else { return }
        guard !isCancelled(id) else { finish(id, error: nil); return }
        guard item.mode == .video, let directory = workingDirectory else { finish(id, error: nil); return }
        let candidates = reportedFiles.isEmpty
            ? ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") && !["part", "tmp", "ytdl"].contains($0.pathExtension) }
            : reportedFiles
        let files = Array(Set(candidates)).filter {
            $0.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/") &&
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard !files.isEmpty else { finish(id, error: "Nenhum arquivo foi encontrado nesse link."); return }
        mutate(id) { $0.status = .converting; $0.progress = nil; $0.detail = nil }
        prepareVideoFiles(files, index: 0, id: id, directory: directory)
    }

    private func prepareVideoFiles(_ files: [URL], index: Int, id: UUID, directory: URL) {
        guard activeID == id, !shuttingDown else { return }
        guard !isCancelled(id) else { finish(id, error: nil); return }
        guard index < files.count else { reportedFiles = files; finish(id, error: nil); return }
        let file = files[index]
        runMediaTool("ffprobe", arguments: VideoCompatibility.probeArguments(for: file), id: id) { [weak self] code, data in
            guard let self else { return }
            guard code == 0, let source = try? VideoPlaybackInfo.parse(data) else {
                self.finish(id, error: "Não consegui verificar esse vídeo. Tente novamente."); return
            }
            if let item = self.items.first(where: { $0.id == id }), let url = URL(string: item.source), GooglePhotosAlbum.isMediaURL(url) { self.updateSavedQuality(id, info: source) }
            self.convertVideoFile(files, index: index, id: id, directory: directory, source: source, engine: .hardware)
        }
    }

    private func convertVideoFile(_ files: [URL], index: Int, id: UUID, directory: URL,
                                  source: VideoPlaybackInfo, engine: VideoConversionEngine) {
        guard activeID == id, !shuttingDown else { return }
        guard !isCancelled(id) else { finish(id, error: nil); return }
        let file = files[index]
        let output = directory.appendingPathComponent(".compatible-\(UUID().uuidString).mp4")
        guard let arguments = VideoCompatibility.conversionArguments(from: file, to: output, info: source, engine: engine) else {
            prepareVideoFiles(files, index: index + 1, id: id, directory: directory); return
        }
        let hardware = VideoCompatibility.usesHardwareEncoder(arguments)
        // A hardware session may reject a format or omit essential metadata. Retry
        // once from the untouched source; a cancelled job never enters a retry.
        let failed: (String) -> Void = { [weak self] message in
            guard let self, self.activeID == id, !self.shuttingDown else { return }
            guard !self.isCancelled(id) else { self.finish(id, error: nil); return }
            try? FileManager.default.removeItem(at: output)
            if hardware {
                self.convertVideoFile(files, index: index, id: id, directory: directory, source: source, engine: .software)
            } else {
                self.finish(id, error: message)
            }
        }
        mutate(id) { $0.progress = nil }
        runMediaTool("ffmpeg", arguments: arguments, id: id, duration: source.duration) { [weak self] code, _ in
            guard let self else { return }
            guard code == 0 else {
                failed("Não consegui preparar esse vídeo para abrir no Mac. Tente novamente."); return
            }
            self.runMediaTool("ffprobe", arguments: VideoCompatibility.probeArguments(for: output), id: id) { [weak self] code, data in
                guard let self else { return }
                guard code == 0, let converted = try? VideoPlaybackInfo.parse(data),
                      VideoCompatibility.outputMatches(converted, source: source) else {
                    failed("Não consegui validar o vídeo preparado. Tente novamente."); return
                }
                // Native thumbnail decoding is performed away from the UI.
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let playable = VideoCompatibility.hasNativePreview(output)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeID == id, !self.shuttingDown else { return }
                        guard !self.isCancelled(id) else { self.finish(id, error: nil); return }
                        guard playable else {
                            failed("O Mac não conseguiu abrir o vídeo preparado. Tente novamente."); return
                        }
                        do {
                            let target = file.deletingPathExtension().appendingPathExtension("mp4")
                            if target == file {
                                _ = try FileManager.default.replaceItemAt(file, withItemAt: output)
                            } else {
                                try FileManager.default.moveItem(at: output, to: target)
                                try FileManager.default.removeItem(at: file)
                            }
                            var prepared = files
                            prepared[index] = target
                            self.updateSavedQuality(id, info: converted)
                            self.prepareVideoFiles(prepared, index: index + 1, id: id, directory: directory)
                        } catch {
                            self.finish(id, error: "Não consegui salvar o vídeo preparado. Confira o espaço disponível.", issue: .storage)
                        }
                    }
                }
            }
        }
    }

    private func updateSavedQuality(_ id: UUID, info: VideoPlaybackInfo) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        var metadata: [String: Any] = ["width": info.displayWidth, "height": info.displayHeight,
                                      "vcodec": info.videoCodec, "acodec": info.audioCodec ?? "none"]
        if let bitrate = info.bitrateKbps { metadata["tbr"] = bitrate }
        if let fps = info.fps { metadata["fps"] = fps }
        guard let data = try? JSONSerialization.data(withJSONObject: metadata),
              let parsed = try? MediaPreview.parse(data, source: item.source),
              var quality = parsed.videoOptions.first else { return }
        if let previous = item.quality {
            quality.id = previous.id
            quality.selector = previous.selector
            if previous.id != "best" { quality.label = quality.label.replacingOccurrences(of: "Máxima · ", with: "") }
        }
        mutate(id) { $0.quality = quality }
    }

    private func runMediaTool(_ tool: String, arguments: [String], id: UUID, duration: Double? = nil,
                              completion: @escaping (Int32, Data) -> Void) {
        guard activeID == id, !shuttingDown else { return }
        guard !isCancelled(id) else { finish(id, error: nil); return }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = resources.appendingPathComponent("tools/" + tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = workingDirectory
        activeProcess = process
        do { try process.run() }
        catch { activeProcess = nil; finish(id, error: "Não consegui preparar esse vídeo. Feche e abra o app novamente."); return }
        resetWatchdog(id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var output = Data()
            var buffer = Data()
            while let data = try? pipe.fileHandleForReading.read(upToCount: 8192), !data.isEmpty {
                if output.count < 2_000_000 { output.append(data) }
                buffer.append(data)
                while let range = buffer.firstRange(of: Data([10])) {
                    let line = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                    buffer.removeSubrange(..<range.upperBound)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeID == id, self.activeProcess === process,
                              !self.isCancelled(id) else { return }
                        self.resetWatchdog(id)
                        if line.hasPrefix("out_time_us="), let microseconds = Double(line.dropFirst(12)),
                           let duration, duration > 0 {
                            self.mutate(id) { $0.progress = min(0.99, max(0, microseconds / 1_000_000 / duration)) }
                        }
                    }
                }
                if buffer.count > 1_000_000 { buffer.removeAll() }
            }
            process.waitUntilExit()
            let code = process.terminationStatus
            let result = output
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeID == id, self.activeProcess === process, !self.shuttingDown else { return }
                self.activeProcess = nil
                self.watchdog?.cancel()
                if self.isCancelled(id) { self.finish(id, error: nil) }
                else { completion(code, result) }
            }
        }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        (activeID == id && activeCancelled) || items.first(where: { $0.id == id })?.status == .cancelled
    }

    private func finish(_ id: UUID, error: String?, issue: DownloadIssue? = nil) {
        guard activeID == id else { return }
        watchdog?.cancel()
        let cancelled = isCancelled(id)
        var message = error
        var saved: URL?
        if !cancelled && error == nil, let directory = workingDirectory {
            let files = reportedFiles.isEmpty ? ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []).filter { !["part", "ytdl", "tmp"].contains($0.pathExtension) && !$0.lastPathComponent.hasPrefix(".") } : reportedFiles
            do {
                // Use the job's parent so changing the destination affects only upcoming jobs.
                let output = directory.deletingLastPathComponent()
                for file in Array(Set(files)) where file.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/") {
                    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                    let target = Self.uniqueTarget(for: file.lastPathComponent, in: output)
                    try FileManager.default.moveItem(at: file, to: target)
                    if saved == nil { saved = target }
                }
                if saved == nil { message = "Nenhum arquivo foi encontrado nesse link." }
            } catch { message = "Não consegui salvar o arquivo. Confira a pasta e o espaço disponível." }
        }
        mutate(id) {
            $0.status = cancelled ? .cancelled : message == nil ? .completed : .failed
            $0.detail = message
            $0.progress = message == nil && !cancelled ? 1 : nil
            $0.fileURL = saved
            $0.issue = message == nil || cancelled ? nil : issue ?? .unknown
        }
        if cancelled && retryAfterCancellation && !shuttingDown {
            mutate(id) {
                $0.status = .queued; $0.detail = nil; $0.progress = nil; $0.fileURL = nil; $0.issue = nil
            }
        }
        if let directory = workingDirectory { try? FileManager.default.removeItem(at: directory) }
        workingDirectory = nil
        activeID = nil
        activeCancelled = false
        retryAfterCancellation = false
        activeProcess = nil
        directTransfer = nil
        saveHistory()
        if !shuttingDown { startNext() }
    }

    static func uniqueTarget(for name: String, in directory: URL) -> URL {
        let clean = DirectTransfer.safeName(name)
        var target = directory.appendingPathComponent(clean)
        let ext = target.pathExtension
        let base = target.deletingPathExtension().lastPathComponent
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(base) (\(number))" + (ext.isEmpty ? "" : ".\(ext)"))
            number += 1
        }
        return target
    }

    static func classifyError(_ text: String) -> DownloadIssue {
        let lower = text.lowercased()
        if lower.contains("drm") { return .drm }
        if lower.contains("not a bot") || lower.contains("automated requests") || lower.contains("captcha") || lower.contains("confirm you’re not") || lower.contains("confirm you're not") { return .botCheck }
        if lower.contains("cookie database") || lower.contains("cookies database") || lower.contains("failed to decrypt") || lower.contains("keychain") || lower.contains("could not copy chrome") || lower.contains("could not find chrome cookies") || lower.contains("failed to extract cookies") || lower.contains("failed to load cookies") || lower.contains("safari cookies") || lower.contains("cookies.binarycookies") { return .browserAccess }
        if lower.contains("private video") || lower.contains("private content") || lower.contains("private post") || lower.contains("login required") || lower.contains("login is required") || lower.contains("log in") || lower.contains("sign in") || lower.contains("authentication required") || lower.contains("requires authentication") || lower.contains("members-only") || lower.contains("join this channel") || lower.contains("age-restricted") || lower.contains("confirm your age") || lower.contains("registered users") { return .authentication }
        if lower.contains("404") || lower.contains("not found") || lower.contains("removed") || lower.contains("unavailable") { return .unavailable }
        if lower.contains("403") || lower.contains("forbidden") || lower.contains("blocked") || lower.contains("429") { return .blocked }
        if lower.contains("timed out") || lower.contains("network") || lower.contains("internet") || lower.contains("resolve") || lower.contains("offline") || lower.contains("hostname") || lower.contains("connection") { return .network }
        if lower.contains("html") || lower.contains("unsupported") || lower.contains("no video") { return .unsupported }
        if lower.contains("space") || lower.contains("permission") || lower.contains("denied") { return .storage }
        return .unknown
    }

    static func friendlyError(_ text: String) -> String {
        switch classifyError(text) {
        case .drm: return "Este conteúdo tem proteção e não pode ser baixado."
        case .botCheck: return "O site pediu uma verificação. Tente novamente ou conecte sua conta."
        case .browserAccess: return "Não consegui usar a sessão do navegador. Reconecte ou escolha outro navegador."
        case .authentication: return "Conecte a conta que tem acesso a esse conteúdo."
        case .unavailable: return "O conteúdo foi removido ou não está disponível."
        case .blocked: return "O site bloqueou o download. Tente novamente mais tarde."
        case .network: return "Confira sua conexão e tente novamente."
        case .unsupported: return "Não encontrei um arquivo para baixar nesse link."
        case .storage: return text.lowercased().contains("space") ? "Não há espaço suficiente para salvar o arquivo." : "Não consegui salvar nessa pasta. Escolha outra pasta."
        case .unknown: return "Não foi possível baixar esse link. Confira o endereço ou tente novamente."
        }
    }

    private func mutate(_ id: UUID, _ body: (inout DownloadItem) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) { body(&items[index]) }
    }

    private func loadHistory() {
        let file = storage.appendingPathComponent("history.json")
        guard let data = try? Data(contentsOf: file), let previous = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        items = previous.prefix(100).map { item in
            var result = item
            if result.status.isActive { result.status = .cancelled; result.progress = nil; result.detail = nil }
            if result.detail == "Esse conteúdo exige acesso à conta. Use um link público." {
                result.detail = "Tente novamente. Se o site pedir sua conta, use Conectar conta."
            }
            return result
        }
    }

    private func saveHistory() {
        try? FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let kept = items.filter { $0.status.isActive } + items.filter { !$0.status.isActive }.prefix(100)
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: storage.appendingPathComponent("history.json"), options: .atomic) }
    }

    private static func terminateTree(_ process: Process) {
        guard process.isRunning else { return }
        let listing = Process()
        listing.executableURL = URL(fileURLWithPath: "/bin/ps")
        listing.arguments = ["-axo", "pid=,ppid="]
        let output = Pipe()
        listing.standardOutput = output
        listing.standardError = FileHandle.nullDevice
        var descendants: [Int32] = []
        if (try? listing.run()) != nil {
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            listing.waitUntilExit()
            let pairs: [(Int32, Int32)] = text.split(separator: "\n").compactMap { row in
                let values = row.split(whereSeparator: { $0.isWhitespace }).compactMap { Int32($0) }
                return values.count == 2 ? (values[0], values[1]) : nil
            }
            var parents = [process.processIdentifier]
            while !parents.isEmpty {
                let children = pairs.filter { parents.contains($0.1) }.map { $0.0 }.filter { !descendants.contains($0) }
                descendants += children
                parents = children
            }
        }
        for pid in descendants.reversed() { kill(pid, SIGTERM) }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

final class DirectTransfer: NSObject, URLSessionDownloadDelegate {
    private let url: URL
    private let directory: URL
    private let allowHTML: Bool
    private let progress: (Int64, Int64) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var result: Result<URL, Error>?

    init(url: URL, directory: URL, allowHTML: Bool, progress: @escaping (Int64, Int64) -> Void, completion: @escaping (Result<URL, Error>) -> Void) {
        self.url = url; self.directory = directory; self.allowHTML = allowHTML; self.progress = progress; self.completion = completion
    }
    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 86400
        config.httpAdditionalHeaders = ["User-Agent": "LinkLivre/2.0"]
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        task = session!.downloadTask(with: url)
        task!.resume()
    }
    func cancel() { task?.cancel() }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) { progress(totalBytesWritten, totalBytesExpectedToWrite) }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw NSError(domain: "LinkLivre", code: (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: "HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)"])
            }
            if !allowHTML && ["text/html", "application/xhtml+xml"].contains(response.mimeType ?? "") {
                throw NSError(domain: "LinkLivre", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported HTML page"])
            }
            let name = Self.safeName(response.suggestedFilename ?? url.lastPathComponent)
            let target = directory.appendingPathComponent(name)
            try FileManager.default.moveItem(at: location, to: target)
            result = .success(target)
        } catch { result = .failure(error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completion(result ?? .failure(error ?? NSError(domain: "LinkLivre", code: 2, userInfo: [NSLocalizedDescriptionKey: "No file found"])))
        session.finishTasksAndInvalidate()
        self.session = nil
        self.task = nil
    }
    static func safeName(_ value: String) -> String {
        let name = value.replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_").components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var clean = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if clean.isEmpty { return "Download" }
        let ext = (clean as NSString).pathExtension
        if clean.utf8.count > 220 {
            var base = (clean as NSString).deletingPathExtension
            let suffix = ext.isEmpty || ext.utf8.count > 30 ? "" : "." + ext
            while base.utf8.count + suffix.utf8.count > 220 { base.removeLast() }
            clean = base + suffix
        }
        return clean.isEmpty ? "Download" : clean
    }
}
