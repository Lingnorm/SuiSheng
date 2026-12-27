import AppKit
import Speech

extension Suite {
    static func targets() {
        let screen = CGRect(x: -1680, y: 140, width: 1680, height: 1050)
        for above in [true, false] {
            let pointer = CGPoint(x: -1040, y: above ? 520 : 1125)
            var previous: ActionTargets?
            for count in 1...4 {
                let text = Array(repeating: "测试", count: count).joined(separator: "\n")
                let face = BubbleFace(state: .init(phase: .recording, title: "听写", text: text),
                                      levels: LevelHistory(), feedback: ActionFeedback(), abovePointer: above)
                let rect = BubblePlacement.frame(for: .init(width: 334, height: face.height),
                                                 pointer: pointer, visible: screen, abovePointer: above)
                let buttons = ActionTargets(frame: rect)
                if let previous {
                    check(buttons.cancel == previous.cancel, "cancel target stays pinned")
                    check(buttons.edit == previous.edit, "edit target stays pinned")
                    check(buttons.write == previous.write, "write target stays pinned")
                }
                previous = buttons
                check(!buttons.cancel.intersects(buttons.edit), "no overlapping hit areas")
                check(!buttons.edit.intersects(buttons.write), "write has its own hit area")
                check(buttons.cancel.minY == rect.minY + ActionTargets.insetY, "always at bottom")
                check(buttons.cancel.minY == buttons.edit.minY && buttons.edit.minY == buttons.write.minY, "same row")
                check(buttons.write.width == buttons.cancel.width && buttons.edit.width == buttons.write.width, "equal width")
                check(buttons.resolve(pointer) == .copy, "original point always copies")
                check(buttons.resolve(buttons.cancel.center) == .cancel, "cancel center")
                check(buttons.resolve(buttons.edit.center) == .edit, "edit center")
                check(buttons.resolve(buttons.write.center) == .write, "write center")
                for x in [buttons.edit.minX - 5, buttons.write.minX - 5] {
                    check(buttons.resolve(.init(x: x, y: buttons.edit.midY)) == .copy, "neutral gap")
                }
                check(buttons.resolve(.init(x: rect.midX, y: rect.midY)) == .copy, "text area copies")
            }
        }
    }

    static func dragIntegration(engine: SpeechEngine, samples: [AnalyzerInput], expected: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(board.setString("保留我", forType: .string), "seed drag test")
        let before = board.changeCount
        var fixture: FixtureSource!
        let bubble = BubbleController()
        let dictation = Dictation(bubble: bubble, pasteboard: board, focusProbe: { .noTarget }) { _, sink, meter in
            fixture = FixtureSource(sink, meter: meter)
            return fixture
        }
        let origin = CGPoint(x: 450, y: 315)
        final class Pointer { var point = CGPoint(x: 450, y: 315) }
        let mouse = Pointer()
        let monitor = MouseMonitor(readDown: { true }, readPoint: { mouse.point })
        monitor.duration = { .quick }
        monitor.didBegin = { dictation.begin(engine: engine, trigger: .middle, at: origin) }
        monitor.didMove = { dictation.drag(to: $0) }
        monitor.didEnd = { dictation.release(at: $0) }
        let press = mouseEvent(.otherMouseDown)
        let move = mouseEvent(.otherMouseDragged)
        let release = mouseEvent(.otherMouseUp)

        mouse.point = origin
        monitor.receive(press)
        try await wait("press for cancel") { dictation.status == .listening(.middle) }
        let first = bubble.targets!
        fixture.send(samples)
        try await wait("saw words before cancelling") { bubble.testState?.text.isEmpty == false && bubble.testState?.phase == .recording }
        mouse.point = first.cancel.center
        monitor.receive(move)
        check(bubble.testHover == .cancel, "cancel hover")
        check(board.changeCount == before, "hover does not commit")
        monitor.receive(release)
        check(dictation.status == .idle, "cancel is immediate")
        check(fixture.ends == 1 && bubble.testState?.title == "已取消", "cancel stops input")
        try await Task.sleep(for: .milliseconds(200))
        check(board.changeCount == before, "late results cannot override cancel")

        mouse.point = origin
        monitor.receive(press)
        try await wait("press for edit") { dictation.status == .listening(.middle) }
        let initial = bubble.targets!
        fixture.send(samples)
        mouse.point = initial.cancel.center
        monitor.receive(move)
        mouse.point = initial.edit.center
        monitor.receive(move)
        check(bubble.testHover == .edit, "editable hover after cancel")
        check(dictation.status == .listening(.middle), "hovering does not stop audio")
        monitor.receive(release)
        check(fixture.ends == 1, "edit stops audio on release")
        try await wait("receive full text in editor") { dictation.status == .editing }
        let editor = dictation.editor!
        check(editor.isEditing && editor.testField.string == expected, "edit receives final transcript")
        check(editor.testCanConfirm, "nonempty editor")
        check(board.changeCount == before, "editor does not copy prematurely")
        check(editor.testField.selectedRange().location == (expected as NSString).length, "caret at end")
        let edited = "第一行内容。\n第二行已经修改。"
        editor.testField.string = edited
        editor.commit()
        check(board.string(forType: .string) == edited, "only edited text is copied")
        check(board.changeCount == before + 1, "one write for edited result")
        check(!editor.isEditing && editor.testField.string.isEmpty && dictation.status == .idle, "editor cleared")
        editor.commit()
        check(board.changeCount == before + 1, "a second commit cannot copy again")

        dictation.begin(engine: engine, trigger: .middle, at: origin)
        dictation.release(at: bubble.targets!.edit.center)
        try await wait("edit an empty dictation") { dictation.status == .editing }
        check(!editor.testCanConfirm, "empty editor cannot overwrite clipboard")
        editor.commit()
        check(dictation.status == .editing, "empty submit stays in editor")
        editor.cancel()
        check(dictation.status == .idle && board.changeCount == before + 1, "cancel editor preserves clipboard")

        mouse.point = origin
        monitor.receive(press)
        try await wait("press for default copy") { dictation.status == .listening(.middle) }
        fixture.send(samples)
        mouse.point = bubble.targets!.edit.center
        monitor.receive(move)
        check(bubble.testHover == .edit, "edit is highlighted before leaving")
        // No move before the up: the release location must win over stale hover.
        mouse.point = origin
        monitor.receive(release)
        try await wait("moving off both buttons restores auto-copy") { dictation.status == .idle }
        check(board.changeCount == before + 2, "one default write")
        check(board.string(forType: .string) == expected, "default auto-copy is unchanged")
        monitor.stop()

        dictation.begin(engine: engine, trigger: .menu, at: origin)
        check(!bubble.testPanel.ignoresMouseEvents, "menu sessions have directly clickable buttons")
        bubble.onAction(.edit)
        try await wait("menu edit") { dictation.status == .editing }
        editor.testField.string = "草稿"
        dictation.cancel(silent: true)
        check(editor.testField.string.isEmpty && board.changeCount == before + 2, "screen lock discards draft")
        bubble.hide()
    }
}

extension CGRect {
    var center: CGPoint { .init(x: midX, y: midY) }
}
