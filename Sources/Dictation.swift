import AppKit
import Speech

@MainActor protocol AudioSource: AnyObject {
    func start()
    func end()
}

extension Microphone: AudioSource {
    @MainActor func end() { stop() }
}

typealias SourceFactory = @MainActor (Double, AudioStream.Continuation,
    @escaping @MainActor @Sendable (Double) -> Void) -> any AudioSource

/// The only component that writes to a pasteboard. A recording gets exactly one
/// chance to commit, after release, never on an intermediate recognition result.
@MainActor final class Dictation {
    enum Status: Equatable {
        case idle, listening(CaptureTrigger), finishing, editing
    }

    let bubble: BubbleController
    private let pasteboard: NSPasteboard
    private let focusProbe: FocusProbe
    private let sourceFactory: SourceFactory
    private var source: (any AudioSource)?
    private var worker: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var token: UUID?
    private var speech = ""
    private var marks = ManualPunctuation()
    private var ending: PunctuationMark?
    private var latest: String { rendered(speech) }
    private var retainedDraft: (text: String, incomplete: Bool)?
    var canRecover: Bool { status == .idle && retainedDraft != nil }

    private func rendered(_ text: String) -> String {
        let marked = marks.applying(to: text)
        guard let ending else { return marked }
        return ManualPunctuation.ending(marked, with: ending)
    }
    private var receivedAudio = false
    private var action = ReleaseAction.copy
    private var focusTask: Task<Void, Never>?
    private var focus = InputFocus.noTarget
    private var chatHandoff: WeChatInput.Handoff?
    private var writeAccess = WriteAccess.noTarget
    private var draftPoint: TranscriptEditor.InsertionPoint?
    private(set) var continuingDraft = false
    private(set) var editor: TranscriptEditor?
    private(set) var status = Status.idle {
        didSet { if oldValue != status { onStatusChange(status) } }
    }
    var onStatusChange: (Status) -> Void = { _ in }

    init(bubble: BubbleController, pasteboard: NSPasteboard = .general,
         focusProbe: @escaping FocusProbe = { [input = FocusedInput()] in await input.probe() },
         sourceFactory: @escaping SourceFactory = { Microphone(rate: $0, sink: $1, meter: $2) }) {
        self.bubble = bubble
        self.pasteboard = pasteboard
        self.focusProbe = focusProbe
        self.sourceFactory = sourceFactory
        bubble.onAction = { [weak self] action in
            guard let self else { return }
            if case .punctuate(let mark) = action, case .listening = self.status {
                // A click keeps the microphone open. Drag-and-release is
                // handled separately in finish, against the final transcript.
                self.marks.choose(mark, after: self.speech)
                self.display()
            } else if action == .copy, self.status == .idle, let text = self.bubble.reviewText {
                self.retainedDraft = nil
                self.copy(text)
            } else if action == .edit, self.canRecover {
                self.recoverDraft()
            } else {
                self.finish(action)
            }
        }
    }

    func begin(engine: SpeechEngine, trigger: CaptureTrigger, at point: CGPoint) {
        if status == .editing {
            guard trigger == .middle, let editor, editor.canDictate(at: point) else { return }
            continuingDraft = true
            editor.setDictating(true)
        } else if status != .idle { return }
        let id = UUID()
        token = id
        action = .copy
        focus = continuingDraft ? .noTarget : .preparing
        writeAccess = continuingDraft ? .available : .preparing
        retainedDraft = nil
        speech = ""
        receivedAudio = false
        status = .listening(trigger)
        bubble.begin(at: point)
        display()
        followFocus(id: id)
        let (stream, sink) = AudioStream.makeStream(bufferingPolicy: .bufferingOldest(512))
        source = sourceFactory(engine.rate, sink) { [weak self] level in
            guard let self, self.token == id, case .listening = self.status else { return }
            if !self.receivedAudio {
                self.receivedAudio = true
                self.display()
            }
            self.bubble.meter(level)
        }
        worker = Task { [weak self] in
            do {
                let text = try await engine.transcribe(stream) { [weak self] text in
                    guard let self, self.token == id else { return }
                    self.speech = text
                    self.display()
                }
                guard let self, self.token == id else { return }
                await self.complete(text, id: id)
            } catch {
                guard let self, self.token == id else { return }
                self.fail(error as? DictationFailure ?? .recognition)
            }
        }
        source?.start()
        // Hard limit in case a mouse disconnects while the physical button is held.
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            guard let self, self.token == id else { return }
            self.finish()
        }
    }

    private func followFocus(id: UUID) {
        focusTask = Task { [weak self, focusProbe, continuingDraft] in
            while !Task.isCancelled {
                // The internal editor needs no Accessibility permission.
                let input = continuingDraft ? .noTarget : await focusProbe()
                guard let self, self.token == id, case .listening = self.status, !Task.isCancelled else { return }
                let channelChanged = self.focus.destination?.isWeChat != input.destination?.isWeChat
                self.focus = input
                let access = continuingDraft
                    ? (self.editor?.insertionPoint == nil ? WriteAccess.noTarget : .available)
                    : input.access
                if self.writeAccess != access || channelChanged {
                    self.writeAccess = access
                    self.display()
                }
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            }
        }
    }

    private func display() {
        switch status {
        case .idle, .editing: break
        case .listening(let trigger):
            let hint = writeAccess == .preparing ? "正在获取输入框…" :
                focus.destination?.isWeChat == true ? "微信兼容写入 · 请核对" :
                continuingDraft ? "松开插入 · 拖动选择" :
                (trigger == .middle ? "松开复制 · 拖动选择" : "菜单栏结束并复制")
            if receivedAudio || !latest.isEmpty {
                bubble.show(.init(phase: .recording, title: continuingDraft ? "正在续写" : "正在听写",
                                  text: latest, hint: hint, trigger: trigger, writeAccess: writeAccess,
                                  inDraft: continuingDraft))
            } else {
                bubble.show(.init(phase: .preparing, title: "准备中", text: "正在开启麦克风…",
                                  hint: hint, trigger: trigger, writeAccess: writeAccess, inDraft: continuingDraft))
            }
        case .finishing:
            let writing = continuingDraft || (action == .write && focus.destination != nil)
            let title = writing ? "正在写入" : (action == .edit ? "正在准备编辑" : "正在识别")
            bubble.show(.init(phase: .finishing, title: title,
                              text: latest.isEmpty ? "正在整理文字…" : latest))
        }
    }

    func drag(to point: CGPoint) {
        guard status == .listening(.middle) else { return }
        bubble.hover(at: point)
    }

    func release(at point: CGPoint) {
        guard status == .listening(.middle) else { return }
        // The final location, not a previously highlighted target, decides.
        finish(bubble.action(at: point))
    }

    func finish(_ action: ReleaseAction = .copy) {
        guard case .listening = status, let id = token else { return }
        if action == .cancel { cancel(); return }
        guard action != .write || writeAccess == .available else { return }
        focusTask?.cancel()
        focusTask = nil
        if case .punctuate(let mark) = action {
            // Releasing on a mark always ends the hold, even if the field
            // vanished. The write path retains the text without auto-copying.
            ending = mark
            self.action = .write
        } else {
            self.action = action
        }
        if focus.destination?.isWeChat == true { chatHandoff = WeChatInput.Handoff() }
        if continuingDraft { draftPoint = editor?.insertionPoint }
        status = .finishing
        source?.end()
        source = nil
        watchdog?.cancel()
        display()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.token == id else { return }
            self.fail(.timeout)
        }
    }

    func cancel(silent: Bool = false) {
        let active = status != .idle
        let keepDraft = continuingDraft && !silent
        clear(cancelWorker: true, next: keepDraft ? .editing : .idle)
        if silent {
            bubble.hide()
        } else if keepDraft {
            bubble.show(.init(phase: .info, title: "已取消本段", text: "原稿已保留"), dismissAfter: 1)
        } else if active {
            bubble.show(.init(phase: .info, title: "已取消", text: "剪贴板未更改"), dismissAfter: 1.2)
        }
    }

    private func clear(cancelWorker: Bool, next: Status = .idle) {
        token = nil
        if next == .editing { editor?.setDictating(false) }
        else { editor?.dismiss() }
        continuingDraft = false
        draftPoint = nil
        action = .copy
        focusTask?.cancel()
        focusTask = nil
        focus = .noTarget
        chatHandoff = nil
        writeAccess = .noTarget
        source?.end()
        source = nil
        if cancelWorker { worker?.cancel() }
        worker = nil
        watchdog?.cancel()
        watchdog = nil
        speech = ""
        marks = ManualPunctuation()
        ending = nil
        retainedDraft = nil
        receivedAudio = false
        status = next
    }

    private func complete(_ recognized: String, id: UUID) async {
        guard status == .finishing else { fail(.interrupted); return }
        let text = rendered(recognized)
        let hasContent = Transcript.meaningful(text) || !marks.isEmpty || ending != nil
        if chatHandoff?.unchanged == false { focus = .noTarget }
        if continuingDraft {
            let point = draftPoint
            let select = action == .edit
            clear(cancelWorker: false, next: .editing)
            if !hasContent {
                bubble.show(.init(phase: .info, title: "没有听清", text: "原稿已保留，请重新长按中键"), dismissAfter: 1.5)
            } else if editor?.receive(text, at: point, select: select) == true {
                bubble.hide()
            } else {
                bubble.show(.init(phase: .info, title: "光标位置已改变", text: "请回到编辑窗口选择插入位置"), dismissAfter: 2)
            }
            return
        }
        if action == .edit { openEditor(text, incomplete: false); return }
        guard hasContent else {
            clear(cancelWorker: false)
            bubble.show(.init(phase: .info, title: "没有听清", text: "剪贴板未更改，请再试一次"),
                        dismissAfter: 2)
            return
        }
        if action == .write {
            let result = await focus.destination?.insert(text) ?? .unconfirmed
            guard self.token == id, !Task.isCancelled else { return }
            finishWriting(text, result: result)
            return
        }
        clear(cancelWorker: false)
        copy(text)
    }

    private func openEditor(_ text: String, incomplete: Bool, unconfirmedWrite: Bool = false) {
        // Hold the chosen external field across local edits and any number of
        // additional dictations. Never retry an ambiguous write automatically.
        let original = unconfirmedWrite || chatHandoff?.unchanged == false ? InputFocus.noTarget : focus
        clear(cancelWorker: incomplete, next: .editing)
        bubble.hide()
        let editor = self.editor ?? TranscriptEditor()
        self.editor = editor
        editor.onCancel = { [weak self] in self?.cancel() }
        editor.onWritten = { [weak self] text, result in
            guard let self, self.status == .editing else { return }
            self.finishWriting(text, result: result)
        }
        editor.onCommit = { [weak self] text in
            guard let self, self.status == .editing else { return }
            self.clear(cancelWorker: false)
            self.copy(text)
        }
        editor.present(text, at: bubble.anchor, incomplete: incomplete, unconfirmedWrite: unconfirmedWrite, focus: original)
    }

    private func finishWriting(_ text: String, result: WriteOutcome) {
        let unavailable = writeAccess.unavailableReason
        clear(cancelWorker: false)
        switch result {
        case .requestedInWeChat:
            bubble.show(.init(phase: .weChatReview, title: "请核对微信输入框", text: text), dismissAfter: 5)
        case .confirmed:
            bubble.show(.init(phase: .written, title: "已写入", text: text), dismissAfter: 1.2)
        case .sentUnverified, .unconfirmed:
            offerRecovery(text, title: result == .sentUnverified ? "请核对输入框" : (unavailable ?? "未能写入"))
        }
    }

    // Keep just this failed attempt in memory until the next hold, explicit
    // recovery, cancellation, screen lock, sleep or exit. No automatic replay.
    private func offerRecovery(_ text: String, title: String, incomplete: Bool = false) {
        retainedDraft = (text, incomplete)
        bubble.show(.init(phase: .writeReview, title: title, text: text), dismissAfter: 8)
    }

    func recoverDraft() {
        guard canRecover, let draft = retainedDraft else { return }
        openEditor(draft.text, incomplete: draft.incomplete, unconfirmedWrite: !draft.incomplete)
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            bubble.show(.init(phase: .copied, title: "已复制到剪贴板", text: text, hint: "⌘ V 粘贴"),
                        dismissAfter: 1.45)
        } else {
            bubble.show(.init(phase: .warning, title: "写入剪贴板失败", text: "请重试"), dismissAfter: 2.5)
        }
    }

    private func fail(_ error: DictationFailure) {
        if continuingDraft {
            clear(cancelWorker: true, next: .editing)
            bubble.show(.init(phase: .warning, title: "原稿已保留", text: error.localizedDescription), dismissAfter: 2.6)
            return
        }
        if status == .finishing, action == .write, Transcript.meaningful(latest) || !marks.isEmpty || ending != nil {
            let draft = latest
            clear(cancelWorker: true)
            offerRecovery(draft, title: "识别未完成", incomplete: true)
            return
        }
        if status == .finishing, action == .edit {
            openEditor(latest, incomplete: true)
            return
        }
        clear(cancelWorker: true)
        bubble.show(.init(phase: .warning, title: "未复制", text: error.localizedDescription), dismissAfter: 2.6)
    }
}
