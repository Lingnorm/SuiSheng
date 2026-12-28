import AppKit
import ApplicationServices
import Speech

/// Exercise the production panels against a fresh Chromium accessibility
/// tree. No AX queries (including app role) before the first dictation probe.
@main @MainActor struct VerifyChromium {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func main() async {
        guard AXIsProcessTrusted() else {
            print("此项独立测试需要已有辅助功能权限的终端。未请求权限。")
            exit(77)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        do {
            let engine = try await SpeechEngine.prepare(.mandarin)
            let samples = try await Fixture.load(URL(fileURLWithPath: CommandLine.arguments[3]), rate: engine.rate)
            for mode in ["rich", "edit", "empty", "caret", "field", "space", "backspace", "deleteSelection",
                         "readonly", "roleOnly", "password"] {
                try await check(mode, engine: engine, samples: samples)
            }
        } catch {
            print("FAIL", error)
            exit(1)
        }
    }

    static func wait(_ message: String, for seconds: Int = 5, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !ready() {
            guard .now < deadline else { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func check(_ mode: String, engine: SpeechEngine, samples: [AnalyzerInput]) async throws {
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent("suisheng-\(UUID())")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: profile) }
        let child = Process()
        let page = URL(fileURLWithPath: CommandLine.arguments[2])
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        child.arguments = ["--user-data-dir=" + profile.path, "--no-first-run", "--no-default-browser-check",
                           "--disable-background-networking", "--disable-sync", "--disable-extensions",
                           "--disable-component-update", "--window-size=550,360", "--app=" + page.absoluteString + "#" + mode]
        child.standardError = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let pid = child.processIdentifier
        let foreground: @Sendable () -> pid_t? = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid ? pid : nil
        }
        try await wait("fixture not foreground", for: 10) { foreground() != nil }
        try await Task.sleep(for: .milliseconds(700))
        guard child.isRunning, foreground() == pid else { throw Failure("fixture lost focus") }
        let input = FocusedInput(frontmost: foreground)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let changes = board.changeCount
        let bubble = BubbleController()
        var source: FixtureSource!
        let session = Dictation(bubble: bubble, pasteboard: board, focusProbe: { await input.probe() }) { _, sink, meter in
            source = FixtureSource(sink, meter: meter)
            return source
        }
        defer { session.cancel(silent: true) }
        let start = ContinuousClock.now
        session.begin(engine: engine, trigger: .middle, at: CGPoint(x: 420, y: 310))
        guard let targets = bubble.targets, bubble.testState?.writeAccess == .preparing,
              bubble.testPanel.isVisible, bubble.testPalette.isVisible, bubble.testEditPalette.isVisible,
              !bubble.testPanel.isKeyWindow, !bubble.testPalette.isKeyWindow, !bubble.testEditPalette.isKeyWindow else {
            throw Failure("invalid initial window or focus state")
        }
        if ["readonly", "roleOnly", "password"].contains(mode) {
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(55))
                guard foreground() == pid, bubble.testState?.writeAccess != .available else {
                    throw Failure("unexpected focus or writable \(mode)")
                }
            }
            guard bubble.testState?.writeAccess == .noTarget else { throw Failure("stuck preparing \(mode)") }
            print("PASS disabled", mode)
            return
        }
        try await wait("cold start did not resolve \(mode)", for: 2) { bubble.testState?.writeAccess == .available }
        let elapsed = start.duration(to: .now)
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(55))
            guard foreground() == pid, bubble.testState?.writeAccess == .available else {
                throw Failure("focus lost while listening in \(mode)")
            }
        }
        let deleting = mode == "backspace" || mode == "deleteSelection"
        let rect: CGRect
        switch mode {
        case "empty": rect = targets.button(for: .question)
        case "space": rect = targets.button(for: .space)
        case "backspace", "deleteSelection": rect = targets.button(for: .deleteBackward)
        default:
            source.send(samples)
            rect = mode == "edit" ? targets.edit : targets.write
        }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        session.drag(to: point)
        session.release(at: point)
        let revision = "核对后写入🙂"
        if mode == "edit" {
            try await wait("original caret unavailable while editing", for: 12) { session.editor?.testCanWrite == true }
            guard let editor = session.editor, editor.testWindow.isKeyWindow else { throw Failure("editor not key") }
            editor.testField.selectAll(nil)
            editor.testField.insertText(revision, replacementRange: editor.testField.selectedRange())
            editor.writeBack()
        }
        try await wait("completion stalled in \(mode)", for: 12) { session.status == .idle }
        guard foreground() == pid, child.isRunning, board.changeCount == changes,
              let state = bubble.testState, !state.text.isEmpty,
              (deleting ? state.title == "已删除" : state.phase == .written) else {
            throw Failure("unconfirmed action, changed focus or clipboard in \(mode)")
        }
        let text = deleting ? "" : mode == "space" ? " " : mode == "empty" ? "？" : mode == "edit" ? revision : state.text
        let expected = mode == "empty" ? text : "前" + text + (mode == "caret" ? "🙂后" : "后")
        // Only the test reads back content, and only from its own process.
        let app = AXUIElementCreateApplication(pid)
        var element: CFTypeRef?, value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
              let element, CFGetTypeID(element) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(element as! AXUIElement, kAXValueAttribute as CFString, &value) == .success,
              value as? String == expected else { throw Failure("unexpected contents in \(mode)") }
        print("PASS cold focus, single action, unchanged clipboard", mode, elapsed)
    }
}
