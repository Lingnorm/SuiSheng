import AppKit
import Speech
import AVFoundation
import Darwin

@main @MainActor struct Suite {
    static var passed = 0
    static func check(_ assertion: @autoclosure () -> Bool, _ message: String,
                      file: StaticString = #fileID, line: UInt = #line) {
        guard assertion() else { fatalError("FAIL \(message)", file: file, line: line) }
        passed += 1
    }

    static func wait(_ message: String, until ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while !ready(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        check(ready(), "Timeout: \(message)")
    }

    static func gestures() {
        var state = HoldGesture()
        let p = CGPoint(x: 12, y: -240)
        for button in [0, 1, 3, 4, 5] {
            check(state.press(button: button, at: p) == .none, "other button")
        }
        check(state.press(button: 2, at: p) == .arm, "arm")
        check(state.release(button: 2) == .disarm, "short click ignored")
        check(state.threshold(at: p, stillDown: true) == .none, "stale deadline")
        check(state.press(button: 2, at: p) == .arm, "rearm")
        check(state.move(to: .init(x: p.x + 11, y: p.y)) == .disarm, "ordinary drag")
        check(state.release(button: 2) == .none, "drag up")
        check(state.press(button: 2, at: p) == .arm, "new press")
        check(state.threshold(at: p, stillDown: false) == .disarm, "missing release during hold")
        check(state.press(button: 2, at: p) == .arm, "press")
        check(state.press(button: 2, at: p) == .none, "duplicate down")
        check(state.move(to: .init(x: p.x + 6, y: p.y - 4)) == .none, "tolerate jitter")
        check(state.threshold(at: p, stillDown: true) == .begin, "start once")
        check(state.threshold(at: p, stillDown: true) == .none, "no double start")
        check(state.move(to: .zero) == .none, "moving while speaking")
        check(state.release(button: 3) == .none, "side button up")
        check(state.release(button: 2) == .finish, "stop once")
        check(state.release(button: 2) == .none, "duplicate up")
    }

    static func layoutAndText() {
        var transcript = Transcript()
        transcript.receive("新", final: false)
        transcript.receive("新年", final: false)
        transcript.receive("新年好", final: true)
        transcript.receive(" ，祝你", final: false)
        check(transcript.text == "新年好，祝你", "replace partial text, trim punctuation")
        transcript.receive(" ，祝你平安！ ", final: true)
        check(transcript.text == "新年好，祝你平安！", "accumulate finalized segments")
        check(Transcript.clean("  Time is 3:00 PM.   ") == "Time is 3:00 PM.", "English spaces")
        check(!Transcript.meaningful("  、。！？\n"), "punctuation is not speech")
        check(Transcript.meaningful("三点"), "Chinese characters")
        check(Transcript.meaningful("1234"), "digits")
        let s = CGSize(width: 334, height: 150)
        for r in [CGRect(x: 0, y: 0, width: 1440, height: 880),
                  CGRect(x: -1980, y: -960, width: 1980, height: 1220),
                  CGRect(x: -390, y: 990, width: 1300, height: 780)] {
            for x in [r.minX, r.midX, r.maxX] {
                for y in [r.minY, r.midY, r.maxY] {
                    let point = CGPoint(x: x, y: y)
                    let f = BubblePlacement.frame(for: s, pointer: point, visible: r)
                    check(r.contains(f), "panel within visible screen")
                    check(!f.contains(point), "panel avoids cursor")
                    if y == r.midY { check(f.minY > y, "prefer above") }
                }
            }
        }
        let long = String(repeating: "今天下午开会。", count: 100) + "最后一句话"
        let lines = BubbleFace.wrap(long)
        check(lines.count == 4, "four-line maximum")
        check(lines.joined().hasSuffix("最后一句话"), "show newest words")
        check(BubbleFace.wrap("第一行\n第二行") == ["第一行", "第二行"], "newline")
        check(BubbleFace.wrap("hello 👋🏽") == ["hello 👋🏽"], "unicode clusters")
        let suite = "local.suisheng.test-\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let settings = SettingsModel(defaults: prefs)
        check(settings.hold == .normal && settings.language == .mandarin, "default settings")
        glassWindows(settings)
        settings.hold = .quick
        check(SettingsModel(defaults: prefs).hold == .quick, "threshold persists")
        let bubble = BubbleController()
        check(!bubble.testPanel.canBecomeKey && !bubble.testPanel.canBecomeMain, "does not steal focus")
        checkGlass(bubble.testPanel, radius: 24)
        checkGlass(bubble.testEditPalette, radius: PalettePlacement.width / 2)
        checkGlass(bubble.testPalette, radius: PalettePlacement.width / 2)
        check(bubble.testPanel.ignoresMouseEvents, "does not eat mouse events")
        check(bubble.testPanel.collectionBehavior.contains(.fullScreenAuxiliary), "full screen spaces")
        bubble.begin(at: .init(x: 20, y: 20))
        bubble.show(.init(phase: .recording, title: "测试", text: long))
        check(bubble.testPanel.frame.height == 194, "panel grows to fit its last four lines")
        bubble.show(.init(phase: .copied, title: "测试", text: "小"))
        check(bubble.testPanel.frame.height == 78, "panel can shrink")
        checkGlass(bubble.testPanel, radius: 24)
        bubble.hide()
    }

    static func checkGlass(_ window: NSWindow, radius: CGFloat) {
        check(!window.isOpaque && window.backgroundColor == .clear, "transparent window outside glass")
        check(!window.hasShadow, "no WindowServer outline outside the corners")
        let layer = window.contentView?.layer
        check(layer?.masksToBounds == true && layer?.cornerCurve == .continuous &&
              layer?.cornerRadius == radius, "outermost layer clips the whole material")
    }

    static func glassWindows(_ model: SettingsModel) {
        let settings = SettingsWindow(model: model).testWindow
        let about = AboutWindow(pictureURL: nil).testWindow
        let editor = TranscriptEditor()
        for window in [settings, about, editor.testWindow] {
            check(!window.styleMask.contains(.titled) && !window.styleMask.contains(.fullSizeContentView),
                  "glass has no underlying titled frame")
            checkGlass(window, radius: 26)
            check(window.canBecomeKey && window.styleMask.contains(.closable), "window accepts keyboard and close")
            check((window.accessibilityCloseButton() as? NSButton)?.isEnabled == true, "accessible close button")
            check((window.accessibilityMinimizeButton() as? NSButton)?.isEnabled == (window === about),
                  "only the about window allows minimizing")
        }
        check(settings.canBecomeMain && about.canBecomeMain, "settings and about can activate")
        let close = NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        check(settings.validateMenuItem(close) && about.validateMenuItem(close), "⌘W stays enabled without a system frame")
        check(!editor.testWindow.canBecomeMain && editor.testWindow.styleMask.contains(.nonactivatingPanel),
              "draft takes keyboard without activating the app")
        var closed = 0
        editor.onCancel = { closed += 1 }
        editor.present("测试草稿", at: .init(x: 420, y: 300))
        (editor.testWindow.accessibilityCloseButton() as? NSButton)?.performClick(nil)
        check(closed == 1, "close routes through the same draft cancellation as Escape")
        editor.dismiss()
        windowDragging()
    }

    static func mouseEvent(_ type: CGEventType) -> NSEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: .init(x: 345, y: 552), mouseButton: .center)!
        return NSEvent(cgEvent: event)!
    }

    static func silence(rate: Double) -> [AnalyzerInput] {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
        return (0..<10).map { _ in
            let frames = Int(rate / 10)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            buffer.int16ChannelData![0].initialize(repeating: 0, count: frames)
            check(AudioPCM.level(buffer) == 0, "quiet RMS")
            return AnalyzerInput(buffer: buffer)
        }
    }

    static func integration(_ file: URL) async throws {
        let engine = try await SpeechEngine.prepare(.mandarin)
        let samples = try await Fixture.load(file, rate: engine.rate)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(board.setString("原来的剪贴板", forType: .string), "seed test pasteboard")
        let before = board.changeCount
        var fixture: FixtureSource!
        let bubble = BubbleController()
        let dictation = Dictation(bubble: bubble, pasteboard: board, focusProbe: { .noTarget }) { _, sink, meter in
            fixture = FixtureSource(sink, meter: meter)
            return fixture
        }
        let point = CGPoint(x: 450, y: 315)
        var physicalDown = true
        let mouse = MouseMonitor(readDown: { physicalDown }, readPoint: { point })
        mouse.duration = { .quick }
        mouse.didBegin = { dictation.begin(engine: engine, trigger: .middle, at: point) }
        mouse.didEnd = { _ in dictation.finish() }
        let down = mouseEvent(.otherMouseDown)
        let up = mouseEvent(.otherMouseUp)
        check(down.buttonNumber == 2 && up.buttonNumber == 2, "real NSEvent middle button mapping")
        mouse.receive(down)
        mouse.receive(up)
        try await Task.sleep(for: .milliseconds(270))
        check(fixture == nil, "short click never opens audio")
        mouse.receive(down)
        try await wait("real hold timer") { dictation.status == .listening(.middle) }
        check(fixture.starts == 1, "opened a single stream")
        fixture.send(samples)
        try await wait("incremental speech") { bubble.testState?.phase == .recording && bubble.testState?.text.isEmpty == false }
        check(board.changeCount == before, "no copy while listening")
        mouse.receive(up)
        check(fixture.ends == 1, "release stops audio immediately")
        try await wait("final result") { dictation.status == .idle }
        let spoken = board.string(forType: .string) ?? ""
        print("Recognized", spoken)
        check(spoken.contains("明天") && spoken.contains("星期五"), "recognized Chinese fixture")
        check(bubble.testState?.phase == .copied, "success feedback")
        let copied = board.changeCount
        check(copied == before + 1, "exactly one new pasteboard owner")
        mouse.receive(up)
        dictation.finish()
        check(board.changeCount == copied, "duplicate release ignored")

        mouse.receive(down)
        try await wait("second hold") { dictation.status == .listening(.middle) }
        fixture.send(silence(rate: engine.rate))
        physicalDown = false
        try await wait("lost mouse up watchdog") { dictation.status == .idle }
        check(fixture.ends == 1, "lost release still closes microphone")
        check(board.changeCount == copied, "silence preserves clipboard")
        check(bubble.testState?.phase == .info, "silence feedback")
        dictation.begin(engine: engine, trigger: .menu, at: point)
        fixture.send(samples)
        dictation.cancel()
        check(fixture.ends == 1, "cancel ends audio")
        dictation.begin(engine: engine, trigger: .menu, at: point)
        dictation.finish()
        try await wait("empty capture") { dictation.status == .idle }
        check(board.changeCount == copied, "cancelled and empty sessions preserve clipboard")

        dictation.begin(engine: engine, trigger: .menu, at: point)
        fixture.sink.finish(throwing: DictationFailure.interrupted)
        try await wait("interrupted recording") { dictation.status == .idle }
        check(bubble.testState?.phase == .warning, "interruption feedback")
        check(board.changeCount == copied, "failure preserves clipboard")
        dictation.begin(engine: engine, trigger: .menu, at: point)
        fixture.send(samples)
        dictation.finish()
        try await wait("menu entry point after errors") { dictation.status == .idle }
        check(board.changeCount == copied + 1, "later recording can copy")
        check(board.string(forType: .string) == spoken, "no previous-session text leaked")
        try await dragIntegration(engine: engine, samples: samples, expected: spoken)
        try await writingIntegration(engine: engine, samples: samples, expected: spoken)
        try await punctuationIntegration(engine: engine, samples: samples, expected: spoken)
        try await editingIntegration(engine: engine, samples: samples, expected: spoken)
        mouse.stop()
        bubble.hide()
    }

    static func main() async throws {
        setbuf(__stdoutp, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        gestures()
        layoutAndText()
        manualMarks()
        editingKeys()
        targets()
        try await editorChecks()
        print("Static checks", passed)
        if CommandLine.arguments.count >= 2 {
            try await protection()
            try await integration(URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        if CommandLine.arguments.count >= 3 {
            try await Render.previews(in: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        print("PASS", passed, "assertions")
    }
}
