import AppKit
import PanelyCore
import SwiftUI

/// Draft text for the composer, kept per project and saved across launches.
@MainActor
final class ComposerModel: ObservableObject {
    @Published var isOpen = false
    @Published var sendToAll = false
    @Published var errorMessage: String?
    @Published var draft = "" {
        didSet {
            guard !loading else { return }
            drafts[projectKey] = draft.isEmpty ? nil : draft
            persist()
        }
    }

    weak var textView: ComposerNSTextView?
    private var drafts: [String: String]
    private var projectKey = ""
    private var loading = false
    private static let defaultsKey = "composerDrafts"

    init() {
        drafts = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    func switchProject(_ path: String, discardCurrent: Bool) {
        if discardCurrent { drafts[projectKey] = nil }
        projectKey = path
        loading = true
        draft = drafts[path] ?? ""
        loading = false
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(drafts, forKey: Self.defaultsKey)
    }

    /// Selected text and its range, when something is selected.
    var selection: (text: String, range: NSRange)? {
        guard let view = textView else { return nil }
        let range = view.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (view.string as NSString).length else { return nil }
        return ((view.string as NSString).substring(with: range), range)
    }

    func remove(range: NSRange) {
        let ns = draft as NSString
        guard NSMaxRange(range) <= ns.length else { return }
        draft = ns.replacingCharacters(in: range, with: "")
    }

    func insertFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let text = urls.map { ShellQuote.quote($0.path) }.joined(separator: " ")
        if let view = textView {
            view.insertText(text, replacementRange: view.selectedRange())
            draft = view.string
        } else {
            draft += (draft.isEmpty || draft.hasSuffix(" ") ? "" : " ") + text
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onSend: ((_ pressReturn: Bool) -> Void)?
    var onClose: (() -> Void)?
    var onFiles: (([URL]) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (event.keyCode == 36 || event.keyCode == 76), flags.contains(.command) {
            onSend?(!flags.contains(.shift))
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?(); return }
        super.keyDown(with: event)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        onFiles?(urls)
        return true
    }
}

struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    let model: ComposerModel
    let font: NSFont
    let lineHeight: CGFloat
    let textColor: NSColor
    let caretColor: NSColor
    let onSend: (Bool) -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = ComposerNSTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.delegate = context.coordinator
        view.string = text
        scroll.documentView = view
        model.textView = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? ComposerNSTextView else { return }
        model.textView = view
        view.onSend = onSend
        view.onClose = onClose
        view.onFiles = { [model] urls in model.insertFiles(urls) }
        if view.string != text { view.string = text }
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeight
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor, .paragraphStyle: style]
        view.defaultParagraphStyle = style
        view.typingAttributes = attributes
        view.insertionPointColor = caretColor
        if let storage = view.textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        init(_ parent: ComposerEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
    }
}

struct ComposerPanel: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @ObservedObject var composer: ComposerModel

    private var font: NSFont {
        NSFontManager.shared.font(withFamily: workspace.settings.composerFont, traits: [], weight: 5, size: 13)
            ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(p.border).frame(height: 1)
            ZStack(alignment: .topLeading) {
                ComposerEditor(
                    text: $composer.draft, model: composer, font: font,
                    lineHeight: CGFloat(workspace.settings.composerLineHeight),
                    textColor: NSColor(hex: workspace.theme.foreground.hex),
                    caretColor: NSColor(hex: workspace.theme.cursor.hex),
                    onSend: { workspace.sendComposer(pressReturn: $0) },
                    onClose: { workspace.closeComposer() }
                )
                if composer.draft.isEmpty {
                    Text("Write a prompt or command…  ⌘↩ sends it to the terminal")
                        .font(.system(size: 13)).foregroundStyle(p.dim)
                        .padding(.leading, 13).padding(.top, 8).allowsHitTesting(false)
                }
            }
            .frame(height: 150)
            .background(p.background)
            Rectangle().fill(p.border).frame(height: 1)
            toolbar
        }
        .background(p.chrome)
        .alert("Composer", isPresented: Binding(
            get: { composer.errorMessage != nil }, set: { if !$0 { composer.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(composer.errorMessage ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            IconButton(systemName: "paperclip") { attachFiles() }.help("Attach files as quoted paths")
            Menu {
                Toggle("Send to All Split Panes", isOn: $composer.sendToAll)
                Divider()
                Toggle("Clear After Sending", isOn: $workspace.settings.composerClearAfterSending)
                Toggle("Clear on Close", isOn: $workspace.settings.composerClearOnClose)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(p.dim)
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30)
            if composer.sendToAll {
                Text("All panes").font(.system(size: 11)).foregroundStyle(p.accent)
            }
            Spacer()
            toolbarButton("Insert", hint: "⇧⌘↩", primary: false) { workspace.sendComposer(pressReturn: false) }
            toolbarButton("Send", hint: "⌘↩", primary: true) { workspace.sendComposer(pressReturn: true) }
            IconButton(systemName: "xmark") { workspace.closeComposer() }.help("Close (Esc)")
        }
        .padding(.horizontal, 8).frame(height: 36)
    }

    private func toolbarButton(_ title: String, hint: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(hint).font(.system(size: 11)).opacity(0.7)
            }
            .foregroundStyle(primary ? p.accentForeground : p.text)
            .padding(.horizontal, 12).frame(height: 26)
            .background(primary ? p.accent : p.selected)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        if panel.runModal() == .OK { composer.insertFiles(panel.urls) }
        DispatchQueue.main.async { composer.textView?.window?.makeFirstResponder(composer.textView) }
    }
}
