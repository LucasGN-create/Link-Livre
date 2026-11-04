import AppKit
import SwiftUI

private typealias LocalState<Value> = SwiftUI.State<Value>

private enum LinkPalette {
    static let canvas = Color(red: 0.965, green: 0.971, blue: 0.955)
    static let ink = Color(red: 0.10, green: 0.16, blue: 0.20)
    static let secondary = Color(red: 0.43, green: 0.49, blue: 0.49)
    static let accent = Color(red: 0.73, green: 0.91, blue: 0.32)
    static let accentSoft = Color(red: 0.92, green: 0.97, blue: 0.83)
    static let line = Color(red: 0.88, green: 0.91, blue: 0.86)
}

struct LinkLivreView: View {
    @ObservedObject var manager: DownloadManager
    @LocalState private var links = ""
    @LocalState private var mode: DownloadMode = .video

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 26)
            composer
                .padding(.bottom, 25)
            downloadList
            footer
        }
        .padding(.horizontal, 36)
        .padding(.top, 43)
        .padding(.bottom, 23)
        .frame(minWidth: 700, minHeight: 550)
        .background(LinkPalette.canvas)
        .foregroundStyle(LinkPalette.ink)
        .environment(\.colorScheme, .light)
        .onChange(of: links) { text in
            manager.selectedQualityID = "best"
            manager.inspect(text, mode: mode)
        }
        .onChange(of: mode) { selectedMode in
            manager.selectedQualityID = "best"
            manager.inspect(links, mode: selectedMode)
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinkPalette.accent)
                    .frame(width: 48, height: 48)
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 24, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Link Livre")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .tracking(-0.7)
                Text("Cole. Baixe. Pronto.")
                    .font(.system(size: 13))
                    .foregroundStyle(LinkPalette.secondary)
            }
            Spacer()
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                LinkTextInput(text: $links, onSubmit: startDownload)
                    .frame(height: 88)
                    .padding(.trailing, 48)
                if links.isEmpty {
                    Text("Cole um ou mais links aqui")
                        .font(.system(size: 15))
                        .foregroundStyle(LinkPalette.secondary.opacity(0.8))
                        .padding(.leading, 17)
                        .padding(.top, 17)
                        .allowsHitTesting(false)
                }
                HStack {
                    Spacer()
                    Button(action: pasteLinks) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(LinkPalette.secondary)
                            .frame(width: 34, height: 34)
                            .background(LinkPalette.canvas, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .help("Colar links")
                    .accessibilityLabel("Colar links")
                }
                .padding(12)
            }
            Rectangle()
                .fill(LinkPalette.line.opacity(0.6))
                .frame(height: 1)
                .padding(.horizontal, 17)
            HStack(spacing: 14) {
                modePicker
                Spacer(minLength: 5)
                Button(action: startDownload) {
                    HStack(spacing: 8) {
                        if manager.engineReady {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(manager.engineReady ? (manager.album == nil ? "Baixar" : "Baixar tudo") : "Preparando…")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(LinkPalette.ink)
                    .frame(minWidth: 112, minHeight: 39)
                    .background(manager.engineReady ? LinkPalette.accent : LinkPalette.line, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!manager.engineReady)
                .keyboardShortcut(.return, modifiers: [])
                .accessibilityHint("Baixa os links no formato selecionado")
            }
            .padding(13)
            if !links.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (mode != .file || manager.album != nil || manager.isInspecting || manager.previewError != nil) {
                qualityControl
                    .padding(.horizontal, 17)
                    .padding(.top, 1)
                    .padding(.bottom, 14)
            }
            if let error = manager.inputError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).textSelection(.enabled)
                }
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 0.66, green: 0.25, blue: 0.18))
                .padding(.horizontal, 17)
                .padding(.bottom, 13)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(LinkPalette.line, lineWidth: 1)
        }
        .shadow(color: LinkPalette.ink.opacity(0.025), radius: 12, x: 0, y: 4)
    }

    private var hasMultipleLinks: Bool {
        links.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count > 1
    }

    private var qualityControl: some View {
        let options = manager.qualityOptions(for: mode)
        let selected = manager.selectedQuality(for: mode)
        return VStack(alignment: .leading, spacing: 5) {
            if let album = manager.album {
                Text(album.title).fontWeight(.medium)
                Text("\(album.videoCount) vídeos · \(album.media.count - album.videoCount) fotos")
                    .foregroundStyle(LinkPalette.secondary)
                Text(mode == .audio ? "Áudio de todos os vídeos" : "Todos os arquivos · maior qualidade")
                    .foregroundStyle(LinkPalette.secondary)
            } else if hasMultipleLinks {
                Label("Maior qualidade em cada link", systemImage: "sparkles")
                    .foregroundStyle(LinkPalette.secondary)
            } else if manager.isInspecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                        .frame(width: 12, height: 12)
                    Text("Consultando link…")
                        .foregroundStyle(LinkPalette.secondary)
                }
            } else {
                if options.count > 1 {
                    Picker("Qualidade", selection: $manager.selectedQualityID) {
                        ForEach(options, id: \.id) { quality in
                            Text(quality.label).tag(quality.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Qualidade do download")
                } else {
                    Text(selected.label)
                        .fontWeight(.medium)
                }
                if let error = manager.previewError {
                    Text(error)
                        .foregroundStyle(LinkPalette.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let detail = selected.detail, !detail.isEmpty {
                    Text(detail)
                        .foregroundStyle(LinkPalette.secondary)
                        .lineLimit(1)
                        .help(detail)
                }
            }
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(DownloadMode.allCases) { option in
                Button {
                    mode = option
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 12))
                        Text(option.label)
                            .font(.system(size: 12, weight: mode == option ? .semibold : .medium))
                    }
                    .foregroundStyle(mode == option ? LinkPalette.ink : LinkPalette.secondary)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(mode == option ? LinkPalette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == option ? [.isSelected] : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Formato do download")
    }

    private var downloadList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Downloads")
                    .font(.system(size: 14, weight: .semibold))
                if !manager.items.isEmpty {
                    Text("\(manager.items.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(LinkPalette.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(LinkPalette.line.opacity(0.5), in: Capsule())
                }
                Spacer()
                if manager.items.contains(where: { !$0.status.isActive }) {
                    Button("Limpar", action: manager.removeFinished)
                        .font(.system(size: 12))
                        .foregroundStyle(LinkPalette.secondary)
                        .buttonStyle(.plain)
                        .help("Remover downloads finalizados da lista")
                }
            }
            .frame(height: 22)
            if manager.items.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 29, weight: .light))
                        .foregroundStyle(LinkPalette.secondary.opacity(0.65))
                    Text("Seus downloads aparecem aqui")
                        .font(.system(size: 13))
                        .foregroundStyle(LinkPalette.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 9) {
                        ForEach(manager.items) { item in
                            DownloadRow(
                                item: item,
                                hasSession: manager.sessionBrowser.isConnected,
                                cancel: { manager.cancel(item.id) },
                                retry: { manager.retry(item.id) },
                                connect: { manager.connectAccount(for: item.id) },
                                reveal: { manager.reveal(item) }
                            )
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.bottom, 15)
    }

    private var footer: some View {
        VStack(spacing: 16) {
            Rectangle().fill(LinkPalette.line).frame(height: 1)
            HStack(spacing: 7) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(LinkPalette.secondary)
                Text("Salvar em")
                    .font(.system(size: 11))
                    .foregroundStyle(LinkPalette.secondary)
                Button(action: manager.chooseFolder) {
                    HStack(spacing: 5) {
                        Text(manager.destination.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LinkPalette.ink)
                }
                .buttonStyle(.plain)
                .help("Escolher pasta: \(manager.destination.path)")
                .accessibilityLabel("Escolher pasta para downloads")
                Spacer(minLength: 15)
                accountControl
                Button(action: manager.openFolder) {
                    HStack(spacing: 6) {
                        Text("Abrir pasta")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LinkPalette.secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var accountControl: some View {
        if manager.sessionBrowser.isConnected {
            Menu {
                Button("Trocar navegador") { manager.connectAccount() }
                Button("Desconectar", action: manager.disconnectAccount)
            } label: {
                Label(manager.sessionBrowser.label, systemImage: "person.crop.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LinkPalette.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Conta conectada por \(manager.sessionBrowser.label)")
            .accessibilityLabel("Conta conectada por \(manager.sessionBrowser.label)")
            .padding(.trailing, 12)
        } else {
            Button { manager.connectAccount() } label: {
                Label("Conectar conta", systemImage: "person.crop.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LinkPalette.secondary)
            }
            .buttonStyle(.plain)
            .help("Conectar a conta de um navegador")
            .accessibilityLabel("Conectar conta")
            .padding(.trailing, 12)
        }
    }

    private func startDownload() {
        guard manager.engineReady else { return }
        if manager.enqueue(links, mode: mode, qualityID: manager.selectedQualityID) { links = "" }
    }

    private func pasteLinks() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        links = links.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : links + "\n" + text
        manager.inputError = nil
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    let hasSession: Bool
    let cancel: () -> Void
    let retry: () -> Void
    let connect: () -> Void
    let reveal: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(item.status == .completed ? LinkPalette.accentSoft : LinkPalette.canvas)
                    .frame(width: 42, height: 42)
                Image(systemName: item.status == .completed ? "checkmark" : item.mode.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(LinkPalette.ink.opacity(0.8))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title.isEmpty ? (URL(string: item.source)?.host ?? item.source) : item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .help(item.source)
                HStack(spacing: 6) {
                    Text(item.status.label)
                    if item.status.isActive, let progress = item.progress {
                        Text("·")
                        Text("\(Int(max(0, min(1, progress)) * 100))%")
                            .monospacedDigit()
                    }
                    if item.status == .completed {
                        Text("·")
                        Text(item.mode.label)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(item.status == .failed ? Color(red: 0.66, green: 0.25, blue: 0.18) : LinkPalette.secondary)
                if item.mode != .file, let quality = item.quality {
                    Text([quality.label, quality.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(LinkPalette.secondary)
                        .lineLimit(1)
                        .help([quality.label, quality.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                }
                if item.status.isActive {
                    if let progress = item.progress {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(LinkPalette.line.opacity(0.65))
                                Capsule().fill(LinkPalette.accent)
                                    .frame(width: geometry.size.width * max(0, min(1, progress)))
                            }
                        }
                        .frame(height: 4)
                        .padding(.top, 1)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(LinkPalette.accent)
                            .frame(height: 4)
                            .padding(.top, 1)
                    }
                } else if item.status == .failed, let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(LinkPalette.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.status.isActive {
                rowButton("xmark", label: "Cancelar download", action: cancel)
            } else if item.status == .completed {
                rowButton("folder", label: "Mostrar arquivo", action: reveal)
            } else if item.status == .failed && item.requiresAccount && !hasSession {
                Button(action: connect) {
                    Label("Conectar", systemImage: "person.crop.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LinkPalette.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(LinkPalette.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .help("Conectar sua conta e tentar novamente")
                .accessibilityLabel("Conectar conta e tentar este download novamente")
            } else {
                rowButton("arrow.clockwise", label: "Tentar novamente", action: retry)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(LinkPalette.line.opacity(0.65), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private func rowButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LinkPalette.secondary)
                .frame(width: 30, height: 30)
                .background(LinkPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct LinkTextInput: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let input = LinkNativeTextView()
        input.delegate = context.coordinator
        input.onSubmit = onSubmit
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.isContinuousSpellCheckingEnabled = false
        input.isGrammarCheckingEnabled = false
        input.isAutomaticLinkDetectionEnabled = false
        input.allowsUndo = true
        input.drawsBackground = false
        input.font = NSFont.systemFont(ofSize: 15)
        input.textColor = NSColor(red: 0.10, green: 0.16, blue: 0.20, alpha: 1)
        input.insertionPointColor = input.textColor ?? .textColor
        input.textContainerInset = NSSize(width: 13, height: 15)
        input.minSize = NSSize(width: 0, height: 0)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.setAccessibilityLabel("Links para baixar")
        input.setAccessibilityHelp("Cole links. Pressione Enter para baixar ou Shift e Enter para uma nova linha.")
        scroll.documentView = input
        DispatchQueue.main.async {
            input.window?.makeFirstResponder(input)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let input = scroll.documentView as? LinkNativeTextView else { return }
        input.onSubmit = onSubmit
        if input.string != text {
            input.string = text
            input.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LinkTextInput
        init(_ parent: LinkTextInput) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let input = notification.object as? NSTextView else { return }
            parent.text = input.string
        }
    }
}

private final class LinkNativeTextView: NSTextView {
    var onSubmit: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.intersection([.shift, .option]).isEmpty {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}
