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
    private let sourceFactory: SourceFactory
    private var source: (any AudioSource)?
    private var worker: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var token: UUID?
    private var latest = ""
    private var receivedAudio = false
    private var offerEdit = false
    private(set) var editor: TranscriptEditor?
    private(set) var status = Status.idle {
        didSet { if oldValue != status { onStatusChange(status) } }
    }
    var onStatusChange: (Status) -> Void = { _ in }

    init(bubble: BubbleController, pasteboard: NSPasteboard = .general,
         sourceFactory: @escaping SourceFactory = { Microphone(rate: $0, sink: $1, meter: $2) }) {
        self.bubble = bubble
        self.pasteboard = pasteboard
        self.sourceFactory = sourceFactory
        bubble.onAction = { [weak self] action in
            guard let self, self.status == .listening(.menu) else { return }
            self.finish(action)
        }
    }

    func begin(engine: SpeechEngine, trigger: CaptureTrigger, at point: CGPoint) {
        guard status == .idle else { return }
        let id = UUID()
        token = id
        offerEdit = false
        latest = ""
        receivedAudio = false
        status = .listening(trigger)
        bubble.begin(at: point)
        display()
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
                    self.latest = text
                    self.display()
                }
                guard let self, self.token == id else { return }
                self.complete(text)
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

    private func display() {
        switch status {
        case .idle, .editing: break
        case .listening(let trigger):
            let hint = trigger == .middle ? "松开复制 · 拖动选择" : "菜单栏结束并复制"
            if receivedAudio || !latest.isEmpty {
                bubble.show(.init(phase: .recording, title: "正在听写", text: latest, hint: hint, clickable: trigger == .menu))
            } else {
                bubble.show(.init(phase: .preparing, title: "准备中", text: "正在开启麦克风…", hint: hint, clickable: trigger == .menu))
            }
        case .finishing:
            bubble.show(.init(phase: .finishing, title: offerEdit ? "正在准备编辑" : "正在识别",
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
        offerEdit = action == .edit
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
        clear(cancelWorker: true)
        if silent {
            bubble.hide()
        } else if active {
            bubble.show(.init(phase: .info, title: "已取消", text: "剪贴板未更改"), dismissAfter: 1.2)
        }
    }

    private func clear(cancelWorker: Bool, next: Status = .idle) {
        token = nil
        editor?.dismiss()
        offerEdit = false
        source?.end()
        source = nil
        if cancelWorker { worker?.cancel() }
        worker = nil
        watchdog?.cancel()
        watchdog = nil
        latest = ""
        receivedAudio = false
        status = next
    }

    private func complete(_ text: String) {
        guard status == .finishing else { fail(.interrupted); return }
        if offerEdit { openEditor(text, incomplete: false); return }
        clear(cancelWorker: false)
        guard Transcript.meaningful(text) else {
            bubble.show(.init(phase: .info, title: "没有听清", text: "剪贴板未更改，请再试一次"),
                        dismissAfter: 2)
            return
        }
        copy(text)
    }

    private func openEditor(_ text: String, incomplete: Bool) {
        clear(cancelWorker: incomplete, next: .editing)
        bubble.hide()
        let editor = self.editor ?? TranscriptEditor()
        self.editor = editor
        editor.onCancel = { [weak self] in self?.cancel() }
        editor.onCommit = { [weak self] text in
            guard let self, self.status == .editing else { return }
            self.clear(cancelWorker: false)
            self.copy(text)
        }
        editor.present(text, at: bubble.anchor, incomplete: incomplete)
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
        if status == .finishing, offerEdit {
            openEditor(latest, incomplete: true)
            return
        }
        clear(cancelWorker: true)
        bubble.show(.init(phase: .warning, title: "未复制", text: error.localizedDescription), dismissAfter: 2.6)
    }
}
