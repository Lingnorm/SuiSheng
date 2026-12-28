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
    override func performClose(_ sender: Any?) { onCancel() }
}

/// Starting or clearing a composition can bypass textDidChange. Selection
/// notifications can arrive before AppKit finishes clearing the marked range.
private final class DraftTextView: NSTextView {
    var onCompositionChange: () -> Void = {}

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if wasComposing != hasMarkedText() { onCompositionChange() }
    }
}

@MainActor final class TranscriptEditor: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let panel: EditorPanel
    private let field = DraftTextView()
    private let confirm = NSButton(title: "复制", target: nil, action: nil)
    private let writeButton = NSButton(title: "写入", target: nil, action: nil)
    private let discard = NSButton(title: "取消", target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    var onCommit: (String) -> Void = { _ in }
    var onWritten: (String, WriteOutcome) -> Void = { _, _ in }
    var onCancel: () -> Void = {}
    private var originalEmpty = false
    private var partial = false
    private var unconfirmedWrite = false
    private var dictating = false
    private var pending: (text: String, select: Bool)?
    private var revision = 0
    private(set) var isEditing = false
    private var originalFocus = InputFocus.noTarget
    private var canWriteBack = false
    private var writing = false
    private var validation: Task<Void, Never>?
    private var submission: Task<Void, Never>?

    struct InsertionPoint: Equatable {
        let range: NSRange
        let revision: Int
    }

    var insertionPoint: InsertionPoint? {
        guard isEditing, panel.firstResponder === field, field.isEditable,
              !field.hasMarkedText(), field.selectedRanges.count == 1 else { return nil }
        #if !TESTING
        guard panel.isKeyWindow else { return nil }
        #endif
        return InsertionPoint(range: field.selectedRange(), revision: revision)
    }

    func canDictate(at point: CGPoint) -> Bool {
        guard isEditing, pending == nil, !dictating, !writing else { return false }
        if !panel.isKeyWindow, panel.frame.contains(point) { bringForward() }
        return insertionPoint != nil
    }

    override init() {
        let size = NSSize(width: 462, height: 248)
        panel = EditorPanel(contentRect: .init(origin: .zero, size: size),
                            styleMask: [.closable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        super.init()
        panel.title = "编辑听写"
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isExcludedFromWindowsMenu = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.onCommit = { [weak self] in self?.commit() }
        panel.onCancel = { [weak self] in self?.cancel() }

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        let glass = NSGlassEffectView(frame: root.frame)
        glass.style = .regular
        glass.cornerRadius = GlassSurface.windowRadius
        glass.contentView = root
        panel.contentView = glass
        GlassTitleBar.install(on: panel, in: root)
        let scroll = NSScrollView(frame: NSRect(x: 14, y: 54, width: size.width - 28, height: size.height - 96))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .lineBorder
        scroll.drawsBackground = true
        // Keep the system color dynamic. Applying alpha here would freeze
        // the appearance from the first time this reusable panel opened.
        scroll.backgroundColor = .textBackgroundColor
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 16
        scroll.layer?.masksToBounds = true
        field.frame = NSRect(origin: .zero, size: scroll.contentSize)
        field.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.textContainer?.containerSize = .init(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = .init(width: 9, height: 12)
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
        field.drawsBackground = false
        field.delegate = self
        field.onCompositionChange = { [weak self] in self?.updateButtons() }
        field.setAccessibilityLabel("听写文字")
        scroll.documentView = field
        root.addSubview(scroll)
        panel.initialFirstResponder = field

        note.frame = NSRect(x: 14, y: 16, width: 202, height: 18)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .labelColor
        root.addSubview(note)
        discard.target = self
        discard.action = #selector(cancel)
        confirm.target = self
        confirm.action = #selector(commit)
        confirm.keyEquivalent = "\r"
        confirm.keyEquivalentModifierMask = [.command]
        writeButton.target = self
        writeButton.action = #selector(writeBack)
        writeButton.isEnabled = false
        for (i, button) in [discard, confirm, writeButton].enumerated() {
            button.bezelStyle = .glass
            button.tintProminence = button === writeButton ? .primary : .none
            button.frame = NSRect(x: 217 + CGFloat(i) * 79, y: 10, width: 73, height: 32)
            root.addSubview(button)
        }
    }

    func present(_ text: String, at point: CGPoint, incomplete: Bool = false,
                 unconfirmedWrite: Bool = false, focus: InputFocus = .noTarget) {
        if isEditing { dismiss() }
        isEditing = true
        originalFocus = focus
        originalEmpty = text.isEmpty
        partial = incomplete
        self.unconfirmedWrite = unconfirmedWrite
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
        watchDestination()
    }

    func bringForward() {
        guard isEditing, !writing else { return }
        #if !TESTING
        panel.makeKeyAndOrderFront(nil)
        #endif
        panel.makeFirstResponder(field)
    }

    func dismiss() {
        guard isEditing else { return }
        isEditing = false
        stopValidation()
        submission?.cancel()
        submission = nil
        writing = false
        originalFocus = .noTarget
        dictating = false
        pending = nil
        panel.orderOut(nil)
        field.string = ""
        field.undoManager?.removeAllActions()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        // Two WeChat conversations can share one window. We cannot prove
        // which conversation is focused again after the user leaves us.
        if !writing && originalFocus.destination?.isWeChat == true {
            originalFocus = .noTarget
            stopValidation()
            updateButtons()
        }
    }

    func textDidChange(_ notification: Notification) {
        revision &+= 1
        updateButtons()
    }

    func setDictating(_ active: Bool) {
        dictating = active
        watchDestination()
        updateButtons()
    }

    private func stopValidation() {
        validation?.cancel()
        validation = nil
        canWriteBack = false
    }

    private func watchDestination() {
        stopValidation()
        guard isEditing, !dictating, !writing, let destination = originalFocus.destination else { return }
        validation = Task { [weak self] in
            while !Task.isCancelled {
                let check = self?.panel.isKeyWindow == true
                    ? (destination.checkWhileEditing ?? destination.isCurrent) : destination.isCurrent
                let valid = await check()
                guard let self, !Task.isCancelled else { return }
                if valid != self.canWriteBack {
                    self.canWriteBack = valid
                    self.updateButtons()
                }
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
        }
    }

    /// Never replace a selection the user made while the recognizer was
    /// finalizing. In that case keep both the draft and the new segment.
    @discardableResult
    func receive(_ text: String, at point: InsertionPoint?, select: Bool) -> Bool {
        guard isEditing else { return false }
        guard let point, point == insertionPoint else {
            pending = (text, select)
            updateButtons()
            return false
        }
        pending = nil
        field.breakUndoCoalescing()
        field.insertText(text, replacementRange: point.range)
        field.breakUndoCoalescing()
        if select {
            field.setSelectedRange(NSRange(location: point.range.location, length: text.utf16.count))
        }
        field.scrollRangeToVisible(field.selectedRange())
        updateButtons()
        return true
    }

    func deleteBackward(at point: InsertionPoint?) -> DeletionOutcome {
        guard let point, point == insertionPoint, pending == nil else { return .unavailable }
        var range = point.range
        if range.length == 0 {
            guard range.location > 0 else { return .atStart }
            range = (field.string as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        field.breakUndoCoalescing()
        field.insertText("", replacementRange: range)
        field.breakUndoCoalescing()
        field.scrollRangeToVisible(field.selectedRange())
        updateButtons()
        return .deleted
    }

    private func updateButtons() {
        let composing = field.hasMarkedText()
        let ready = !dictating && !writing && !composing
        let empty = field.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        confirm.isEnabled = ready && (!empty || pending != nil)
        writeButton.isEnabled = ready && canWriteBack && !empty && pending == nil
        confirm.tintProminence = writeButton.isEnabled ? .none : .primary
        writeButton.tintProminence = writeButton.isEnabled ? .primary : .none
        writeButton.bezelColor = writeButton.isEnabled ? NSColor(red: 0.028, green: 0.49, blue: 0.405, alpha: 1) : nil
        if originalFocus.access == .needsPermission {
            writeButton.toolTip = WriteAccess.needsPermission.help
        } else if originalFocus.access == .preparing {
            writeButton.toolTip = "打开编辑前还没有获取到光标。请复制，或下次等「写入」亮起后再编辑"
        } else if !canWriteBack {
            writeButton.toolTip = "打开编辑前的输入框或光标位置不可用"
        } else if originalFocus.destination?.isWeChat == true {
            writeButton.toolTip = "写入原微信窗口，请核对输入框内容"
        } else {
            writeButton.toolTip = "将整份草稿写入原来的光标位置或替换选区"
        }
        confirm.title = pending == nil ? "复制" : "插入"
        confirm.toolTip = pending == nil ? "复制编辑后的文字（⌘↩）" : "在新光标位置插入这段听写（⌘↩）"
        discard.toolTip = dictating || pending != nil ? "只取消本段听写（Esc）" : "放弃本次编辑（Esc）"
        if dictating {
            note.stringValue = "正在续写 · Esc 取消本段"
        } else if composing {
            note.stringValue = "请先确认输入法候选字"
        } else if pending != nil {
            note.stringValue = "点选插入位置，再点「插入」"
        } else if unconfirmedWrite {
            note.stringValue = "未确认写入，请核对后复制"
        } else if originalFocus.access == .preparing {
            note.stringValue = "未获取到原光标，可复制后粘贴"
        } else if empty {
            note.stringValue = originalEmpty ? "未听清，可长按中键重试" : "输入文字或长按中键续写"
        } else if partial {
            note.stringValue = "识别未完成，请核对后复制"
        } else if originalFocus.destination?.isWeChat == true && canWriteBack {
            note.stringValue = "微信兼容写入 · 请核对输入框"
        } else {
            note.stringValue = "长按中键续写 · ⌘↩ 复制"
        }
    }

    @objc func commit() {
        guard isEditing, !dictating, !writing, !field.hasMarkedText() else { return }
        if let pending {
            bringForward()
            receive(pending.text, at: insertionPoint, select: pending.select)
            return
        }
        guard !field.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onCommit(field.string)
    }

    @objc func writeBack() {
        guard isEditing, !dictating, !writing, pending == nil, !field.hasMarkedText(),
              canWriteBack, let destination = originalFocus.destination else { return }
        let text = field.string
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let handoff = destination.isWeChat ? WeChatInput.Handoff() : nil
        writing = true
        stopValidation()
        updateButtons()
        // Give keyboard focus back before dispatching any Unicode input.
        // Keep the actual text and undo history intact until we know the result.
        panel.orderOut(nil)
        submission = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            let outcome = await destination.isCurrent() && handoff?.unchanged != false && !Task.isCancelled
                ? await destination.insert(text) : WriteOutcome.unconfirmed
            guard let self, self.isEditing, !Task.isCancelled else { return }
            self.submission = nil
            self.writing = false
            if outcome == .unconfirmed {
                self.unconfirmedWrite = true
                self.originalFocus = .noTarget
                self.updateButtons()
                self.bringForward()
            } else {
                self.onWritten(text, outcome)
            }
        }
    }

    @objc func cancel() {
        guard isEditing, !writing else { return }
        if pending != nil {
            pending = nil
            updateButtons()
            return
        }
        onCancel()
    }

    #if TESTING || FOCUS_TEST
    var testWindow: NSPanel { panel }
    var testContent: NSView { (panel.contentView as! NSGlassEffectView).contentView! }
    var testField: NSTextView { field }
    var testCanConfirm: Bool { confirm.isEnabled }
    var testCanWrite: Bool { writeButton.isEnabled }
    var testIsWriting: Bool { writing }
    var testNote: String { note.stringValue }
    var testPending: String? { pending?.text }
    #endif
}
