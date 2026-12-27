import AppKit

/// The display bubble never takes focus. Only an explicit Edit gesture presents
/// this separate key panel. A nonactivating panel returns focus on dismissal.
private final class EditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onCommit: () -> Void = {}
    var onCancel: () -> Void = {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers == .command, event.keyCode == 36 || event.keyCode == 76 {
            onCommit()
            return true
        }
        if event.keyCode == 53, modifiers.isEmpty, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            onCancel()
            return true
        }
        if let text = firstResponder as? NSTextView {
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": text.selectAll(nil); return true
                case "c": text.copy(nil); return true
                case "v": text.pasteAsPlainText(nil); return true
                case "x": text.cut(nil); return true
                case "z": text.undoManager?.undo(); return true
                case "w": onCancel(); return true
                default: break
                }
            } else if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                text.undoManager?.redo()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

@MainActor final class TranscriptEditor: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let panel: EditorPanel
    private let field = NSTextView()
    private let confirm = NSButton(title: "复制", target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    var onCommit: (String) -> Void = { _ in }
    var onCancel: () -> Void = {}
    private var originalEmpty = false
    private var partial = false
    private(set) var isEditing = false

    override init() {
        let size = NSSize(width: 390, height: 199)
        panel = EditorPanel(contentRect: .init(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        super.init()
        panel.title = "编辑听写"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isExcludedFromWindowsMenu = true
        panel.isRestorable = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.onCommit = { [weak self] in self?.commit() }
        panel.onCancel = { [weak self] in self?.cancel() }

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = root
        let scroll = NSScrollView(frame: NSRect(x: 14, y: 52, width: 362, height: 136))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 9
        scroll.layer?.masksToBounds = true
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.gray.withAlphaComponent(0.26).cgColor
        field.frame = NSRect(origin: .zero, size: scroll.contentSize)
        field.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.textContainer?.containerSize = .init(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = .init(width: 7, height: 10)
        field.isRichText = false
        field.importsGraphics = false
        field.isEditable = true
        field.isSelectable = true
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        field.font = .systemFont(ofSize: 16)
        field.textColor = .textColor
        field.backgroundColor = .textBackgroundColor
        field.delegate = self
        field.setAccessibilityLabel("听写文字")
        scroll.documentView = field
        root.addSubview(scroll)
        panel.initialFirstResponder = field

        note.frame = NSRect(x: 14, y: 16, width: 202, height: 18)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        root.addSubview(note)
        let discard = NSButton(title: "取消", target: self, action: #selector(cancel))
        discard.bezelStyle = .rounded
        discard.frame = NSRect(x: 219, y: 10, width: 75, height: 32)
        discard.toolTip = "放弃本次编辑（Esc）"
        root.addSubview(discard)
        confirm.target = self
        confirm.action = #selector(commit)
        confirm.frame = NSRect(x: 300, y: 10, width: 76, height: 32)
        confirm.bezelStyle = .rounded
        confirm.bezelColor = NSColor(red: 0.028, green: 0.49, blue: 0.405, alpha: 1)
        confirm.keyEquivalent = "\r"
        confirm.keyEquivalentModifierMask = [.command]
        confirm.toolTip = "复制编辑后的文字（⌘↩）"
        root.addSubview(confirm)
    }

    func present(_ text: String, at point: CGPoint, incomplete: Bool = false) {
        isEditing = true
        originalEmpty = text.isEmpty
        partial = incomplete
        field.string = text
        field.undoManager?.removeAllActions()
        updateButtons()
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1100, height: 700)
        let rect = BubblePlacement.frame(for: panel.frame.size, pointer: point, visible: visible)
        panel.setFrame(rect, display: true)
        let caret = NSRange(location: (text as NSString).length, length: 0)
        field.setSelectedRange(caret)
        bringForward()
        field.scrollRangeToVisible(caret)
    }

    func bringForward() {
        guard isEditing else { return }
        #if !TESTING
        panel.makeKeyAndOrderFront(nil)
        #endif
        panel.makeFirstResponder(field)
    }

    func dismiss() {
        guard isEditing else { return }
        isEditing = false
        panel.orderOut(nil)
        field.string = ""
        field.undoManager?.removeAllActions()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    func textDidChange(_ notification: Notification) { updateButtons() }

    private func updateButtons() {
        let empty = field.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        confirm.isEnabled = !empty
        if empty {
            note.stringValue = originalEmpty ? "未听清，可直接输入文字" : "输入文字后即可复制"
        } else if partial {
            note.stringValue = "识别未完成，请核对后复制"
        } else {
            note.stringValue = "Esc 取消    ⌘↩ 复制"
        }
    }

    @objc func commit() {
        guard isEditing, !field.hasMarkedText(),
              !field.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onCommit(field.string)
    }

    @objc func cancel() {
        guard isEditing else { return }
        onCancel()
    }

    #if TESTING
    var testWindow: NSPanel { panel }
    var testField: NSTextView { field }
    var testCanConfirm: Bool { confirm.isEnabled }
    #endif
}
