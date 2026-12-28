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
                let body = BubblePlacement.frame(for: .init(width: BubbleFace.width, height: face.height),
                                                 pointer: pointer, visible: screen, abovePointer: above)
                let (rect, left, palette) = PalettePlacement.frames(body: body, maxHeight: BubbleFace.maxHeight,
                                                             pointer: pointer, visible: screen)
                let buttons = ActionTargets(frame: rect, left: left, right: palette)
                if let previous {
                    check(buttons.cancel == previous.cancel, "cancel target stays pinned")
                    check(buttons.edit == previous.edit, "edit target stays pinned")
                    check(buttons.write == previous.write, "write target stays pinned")
                }
                check(!buttons.cancel.intersects(buttons.edit), "no overlapping hit areas")
                check(!buttons.edit.intersects(buttons.write), "write has its own hit area")
                check(buttons.cancel.minY == rect.minY + ActionTargets.insetY, "always at bottom")
                check(buttons.cancel.minY == buttons.edit.minY && buttons.edit.minY == buttons.write.minY, "same row")
                check(buttons.write.width == buttons.cancel.width && buttons.edit.width == buttons.write.width, "equal width")
                check(buttons.resolve(pointer) == .copy, "original point always copies")
                check(buttons.resolve(buttons.cancel.center) == .cancel, "cancel center")
                check(buttons.resolve(buttons.edit.center) == .edit, "edit center")
                check(buttons.resolve(buttons.write.center) == .write, "write center")
                check(palette.minX == rect.maxX + PalettePlacement.gap, "separate palette on the right")
                check(left.maxX == rect.minX - PalettePlacement.gap && left.midY == palette.midY, "centered left bar")
                check(left.width == palette.width && left.height < palette.height, "shared width, two rows on left")
                let space = buttons.button(for: .space)
                let backspace = buttons.button(for: .deleteBackward)
                check(left.contains(space) && left.contains(backspace) && space.minY > backspace.maxY, "space above delete")
                check(buttons.resolve(space.center) == .key(.space), "space hit region")
                check(buttons.resolve(backspace.center) == .key(.deleteBackward), "backspace hit region")
                check(buttons.resolve(.init(x: left.midX, y: backspace.maxY + 1)) == .copy, "space/delete gap is neutral")
                check(buttons.resolve(.init(x: left.midX, y: left.maxY - 5)) == .copy, "grip never deletes")
                if let previous { check(previous.left == left, "left bar pinned as text grows") }
                var upperEdge = palette.maxY
                for mark in PunctuationMark.allCases {
                    let box = buttons.button(for: mark)
                    check(palette.contains(box) && !rect.intersects(box), "mark in sibling panel")
                    check(box.maxY < upperEdge, "marks ordered without overlap")
                    check(buttons.resolve(box.center) == .key(.mark(mark)), "mark center matches glyph")
                    if let previous { check(previous.button(for: mark) == box, "punctuation fixed while text grows") }
                    check(buttons.resolve(.init(x: box.midX, y: box.maxY + 1)) == .copy, "neutral punctuation gap")
                    upperEdge = box.minY
                }
                for x in [buttons.edit.minX - 5, buttons.write.minX - 5] {
                    check(buttons.resolve(.init(x: x, y: buttons.edit.midY)) == .copy, "neutral gap")
                }
                check(buttons.resolve(.init(x: rect.midX, y: rect.midY)) == .copy, "text area copies")
                previous = buttons
            }
        }
        for p in [CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX - 1, y: screen.maxY - 1),
                  CGPoint(x: screen.maxX - 12, y: screen.midY), CGPoint(x: screen.midX, y: screen.midY)] {
            let size = CGSize(width: BubbleFace.width, height: BubbleFace.maxHeight)
            let body = BubblePlacement.frame(for: size, pointer: p, visible: screen)
            let layout = PalettePlacement.frames(body: body, maxHeight: size.height,
                                                  pointer: p, visible: screen)
            let safe = screen.insetBy(dx: 10, dy: 10)
            check(safe.contains(layout.body) && safe.contains(layout.right) && safe.contains(layout.left), "three panels fit at screen edges")
            check(layout.right.minX == layout.body.maxX + PalettePlacement.gap, "right margin at screen edge")
            check(!layout.right.contains(p) && !layout.left.contains(p) && !layout.body.contains(p), "initial press never selects an action")
            for invalid in [layout.body.origin, p, CGPoint(x: screen.maxX + 20, y: screen.midY)] {
                let result = PalettePlacement.frames(body: body, maxHeight: size.height,
                                                      pointer: p, visible: screen, custom: [.left: invalid, .right: invalid])
                check(result.right == layout.right && result.left == layout.left, "ignore a conflicting or offscreen saved position")
            }
        }
        detachedPalette()
    }

    private static func detachedPalette() {
        guard let screen = NSScreen.main?.visibleFrame, screen.width > 760 else { return }
        let bubble = BubbleController()
        let panel = bubble.testPanel
        let palette = bubble.testPalette
        let left = bubble.testEditPalette
        let anchor = screen.center
        let listening = BubbleState(phase: .recording, title: "听写", text: "今天", trigger: .middle)
        bubble.begin(at: anchor)
        bubble.show(listening)
        check(panel !== palette && panel !== left && left !== palette && palette.parent == nil && left.parent == nil,
              "three independent windows")
        check(!left.canBecomeMain && !left.canBecomeKey && !left.ignoresMouseEvents &&
              left.styleMask.contains(.nonactivatingPanel), "left bar accepts clicks without taking focus")
        let initialLeft = left.frame
        let oldDelete = bubble.targets!.button(for: .deleteBackward).center
        check(!palette.canBecomeMain && !palette.canBecomeKey && palette.styleMask.contains(.nonactivatingPanel),
              "the palette never takes the target's focus")
        check(!palette.ignoresMouseEvents && !panel.ignoresMouseEvents, "live buttons accept clicks")
        let initial = palette.frame
        let mainFrame = panel.frame
        let oldHit = bubble.targets!.button(for: .comma).center
        let moved = CGPoint(x: screen.minX + 30, y: screen.minY + 35)
        bubble.testMovePalette(to: moved, finished: false)
        check(palette.frame.origin == moved && panel.frame == mainFrame, "left drag moves the palette only")
        bubble.testMovePalette(to: moved)
        check(bubble.action(at: oldHit) == .copy, "no stale drop target")
        for mark in PunctuationMark.allCases {
            let hit = bubble.targets!.button(for: mark).center
            check(bubble.action(at: hit) == .key(.mark(mark)), "drop uses the moved window")
        }
        let other = CGPoint(x: screen.maxX - 80, y: screen.minY + 35)
        bubble.testMovePalette(.left, to: other, finished: false)
        bubble.testMovePalette(.left, to: other)
        check(palette.frame.origin == moved && left.frame.origin == other && panel.frame == mainFrame,
              "each side detaches independently")
        check(bubble.action(at: oldDelete) == .copy, "former position never deletes")
        check(bubble.action(at: bubble.targets!.button(for: .deleteBackward).center) == .key(.deleteBackward),
              "drag release follows detached left bar")
        bubble.testMovePalette(.left, to: moved, finished: false)
        bubble.testMovePalette(.left, to: moved)
        check(left.frame.origin == other && palette.frame.origin == moved, "reject overlapping drop")
        var long = listening
        long.text = "今天\n明天\n后天\n星期五"
        bubble.show(long)
        check(palette.frame.origin == moved && panel.frame.minY == mainFrame.minY, "new text preserves the palette")
        bubble.show(.init(phase: .finishing, title: "整理中", text: long.text))
        check(palette.ignoresMouseEvents && left.ignoresMouseEvents && bubble.targets == nil, "palette inactive after release")
        bubble.begin(at: anchor)
        bubble.show(listening)
        check(palette.frame.origin == moved && left.frame.origin == other, "custom locations kept between holds")
        bubble.testMovePalette(.left, to: nil)
        check(left.frame == initialLeft && palette.frame.origin == moved, "double click left resets left alone")
        bubble.testMovePalette(to: nil)
        check(palette.frame == initial && panel.frame == mainFrame, "double click restores the default")
        bubble.hide()
        check(palette.ignoresMouseEvents && panel.ignoresMouseEvents && bubble.targets == nil, "dismiss both surfaces")
        var clicks: [ReleaseAction] = []
        bubble.onAction = { clicks.append($0) }
        bubble.begin(at: anchor)
        bubble.showExample("明天")
        bubble.testSelectMark(.comma)
        bubble.showExample("明天见")
        check(palette.ignoresMouseEvents == false && panel.ignoresMouseEvents, "preview activates only the palette")
        check(bubble.testState?.text == "明天见，", "preview updates without losing a mark")
        bubble.testSelectMark(.question)
        bubble.testMovePalette(to: moved)
        check(bubble.testState?.text == "明天见？" && clicks.isEmpty, "preview does not dispatch a dictation action")
        bubble.testSelectKey(.space)
        check(bubble.testState?.text == "明天见？ " && !left.ignoresMouseEvents, "space in preview")
        for _ in 0..<7 { bubble.testSelectKey(.deleteBackward) }
        check(bubble.testState?.text == "" && clicks.isEmpty, "preview cannot delete even when empty")
        bubble.begin(at: anchor)
        bubble.show(listening)
        check(palette.frame.origin == moved && bubble.testState?.text == "今天", "only the layout leaves the preview")
        bubble.testSelectMark(.exclamation)
        check(clicks == [.key(.mark(.exclamation))], "live palette forwards its selection exactly once")
        bubble.hide()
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
