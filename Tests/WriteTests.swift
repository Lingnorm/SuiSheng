import AppKit
import Speech

/// Only this isolated fixture can receive the suite's transcripts.
private actor FixtureInput {
    var access = WriteAccess.needsPermission
    var identity = 0
    var probes = 0
    var writes: [String] = []
    func change(_ state: WriteAccess) {
        identity += 1
        access = state
    }

    func probe() -> InputFocus {
        probes += 1
        switch access {
        case .needsPermission: return .needsPermission
        case .noTarget: return .noTarget
        case .available:
            let expected = identity
            return .editable { [self] text in await write(text, expected: expected) }
        }
    }

    private func write(_ text: String, expected: Int) -> Bool {
        guard access == .available, expected == identity else { return false }
        writes.append(text)
        return true
    }
}

extension Suite {
    static func editorChecks() async throws {
        let unauthorized = FocusedInput(frontmost: { fatalError("queried an app without permission") },
                                        trusted: { false })
        let denied = await unauthorized.probe()
        check(denied.access == .needsPermission, "no AX prompt, no inspection without permission")
        let absent = FocusedInput(frontmost: { nil }, trusted: { true })
        let missing = await absent.probe()
        check(missing.access == .noTarget, "missing frontmost application")
        let ownApp = FocusedInput(frontmost: { getpid() }, trusted: { true })
        let own = await ownApp.probe()
        check(own.access == .noTarget, "never deliver cross-app events to self")
        let editor = TranscriptEditor()
        let original = "甲🙂乙\n保持原文"
        editor.present(original, at: .init(x: 420, y: 315))
        let field = editor.testField
        field.setSelectedRange(.init(location: 1, length: 2))
        let point = editor.insertionPoint
        check(point != nil, "single local selection is editable")
        check(editor.receive("新文字", at: point, select: false), "replace a multi-unit character")
        check(field.string == "甲新文字乙\n保持原文", "replace only selection")
        check(field.selectedRange() == NSRange(location: 4, length: 0), "selection collapses after insert")
        field.undoManager?.undo()
        check(field.string == original, "one undo restores previous draft")
        field.undoManager?.redo()
        check(field.string == "甲新文字乙\n保持原文", "redo restores inserted words")
        field.setSelectedRange(.init(location: 1, length: 0))
        check(editor.receive("👩🏽‍💻好", at: editor.insertionPoint, select: true), "insert at caret")
        check((field.string as NSString).substring(with: field.selectedRange()) == "👩🏽‍💻好", "select just new Unicode words")
        let before = field.string
        let stale = editor.insertionPoint
        field.setSelectedRange(.init(location: 0, length: 0))
        check(!editor.receive("补充", at: stale, select: false), "do not overwrite a new selection")
        check(field.string == before && editor.testPending == "补充", "preserve both original and pending text")
        editor.commit()
        check(field.string == "补充" + before && editor.testPending == nil, "explicit insert on moved caret")
        check(!editor.receive("未插入", at: nil, select: false), "no insertion when focus was lost")
        editor.cancel()
        check(editor.isEditing && field.string == "补充" + before && editor.testPending == nil, "discard only pending part")
        field.isEditable = false
        check(editor.insertionPoint == nil, "read-only local editor")
        editor.dismiss()
        check(editor.insertionPoint == nil && !editor.isEditing && field.string.isEmpty, "close erases draft")
    }

    static func writingIntegration(engine: SpeechEngine, samples: [AnalyzerInput], expected: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(board.setString("不应改变", forType: .string), "seed writing clipboard")
        let before = board.changeCount
        let input = FixtureInput()
        let bubble = BubbleController()
        var source: FixtureSource!
        let dictation = Dictation(bubble: bubble, pasteboard: board, focusProbe: { await input.probe() }) { _, sink, meter in
            source = FixtureSource(sink, meter: meter)
            return source
        }
        let anchor = CGPoint(x: 420, y: 310)
        func begin(_ trigger: CaptureTrigger = .middle) {
            dictation.begin(engine: engine, trigger: trigger, at: anchor)
            check(dictation.status == .listening(trigger), "began desired mode")
        }

        begin()
        try await wait("permission state appears") { bubble.testState?.writeAccess == .needsPermission }
        check(!bubble.testPanel.ignoresMouseEvents && !bubble.testPanel.canBecomeKey, "passive but clickable during hold")
        let target = bubble.targets!.write.center
        dictation.drag(to: target)
        check(bubble.testHover == .copy && bubble.testOverDisabledWrite, "disabled target explains why without highlighting")
        bubble.onAction(.write)
        check(dictation.status == .listening(.middle) && source.ends == 0, "click on disabled write does nothing")
        await input.change(.available)
        try await wait("focused field enables write") { bubble.testState?.writeAccess == .available }
        dictation.drag(to: target)
        check(bubble.testHover == .write && !bubble.testOverDisabledWrite, "enabled target highlights")
        await input.change(.noTarget)
        try await wait("losing focus disables write") { bubble.testState?.writeAccess == .noTarget }
        check(bubble.testHover == .copy && bubble.action(at: target) == .copy, "no stale highlight or write")
        await input.change(.available)
        try await wait("regaining focus") { bubble.testState?.writeAccess == .available }
        source.send(samples)
        dictation.release(at: target)
        check(source.ends == 1 && dictation.status == .finishing, "drop on write stops the stream")
        bubble.onAction(.write)
        dictation.release(at: anchor)
        try await wait("insert once") { dictation.status == .idle }
        let first = await input.writes
        check(first == [expected], "one insertion of final text")
        check(board.changeCount == before && bubble.testState?.phase == .written, "insert does not copy")
        check(bubble.testPanel.ignoresMouseEvents, "confirmation is passive")
        let stopped = await input.probes
        try await Task.sleep(for: .milliseconds(220))
        let now = await input.probes
        check(now == stopped, "focus polling stops when idle")

        for trigger in [CaptureTrigger.menu, .middle] {
            begin(trigger)
            try await wait("clickable write") { bubble.testState?.writeAccess == .available }
            source.send(samples)
            bubble.onAction(.write)
            try await wait("click to insert") { dictation.status == .idle }
        }
        let all = await input.writes
        check(all == Array(repeating: expected, count: 3), "menu and middle support click")
        check(board.changeCount == before, "direct clicks preserve clipboard")

        begin()
        try await wait("write before focus moves") { bubble.testState?.writeAccess == .available }
        source.send(samples)
        bubble.onAction(.write)
        await input.change(.available)
        try await wait("moved focus keeps transcript in editor") { dictation.status == .editing }
        let editor = dictation.editor!
        check(editor.testNote.contains("未确认写入") && editor.testField.string == expected, "preserve whole result on write failure")
        let afterChange = await input.writes
        check(afterChange == all && board.changeCount == before, "never redirect to another control")
        editor.cancel()

        await input.change(.needsPermission)
        begin()
        bubble.onAction(.edit)
        try await wait("empty editable draft") { dictation.status == .editing }
        check(!editor.testCanConfirm, "empty draft can be dictated into")
        let probeCount = await input.probes
        let mouse = MouseMonitor(readDown: { true }, readPoint: { anchor })
        mouse.duration = { .quick }
        mouse.didBegin = { begin() }
        mouse.didMove = { dictation.drag(to: $0) }
        mouse.didEnd = { dictation.release(at: $0) }
        mouse.receive(mouseEvent(.otherMouseDown))
        try await wait("middle hold inside editor") { dictation.continuingDraft }
        check(bubble.testState?.writeAccess == .available, "draft needs no AX permission")
        check(editor.isEditing && !editor.testCanConfirm, "editor retained with confirm paused")
        source.send(samples)
        mouse.receive(mouseEvent(.otherMouseUp))
        try await wait("automatic insertion inside draft") { dictation.status == .editing }
        check(editor.testField.string == expected && editor.testCanConfirm, "empty draft filled after release")
        check(editor.testField.selectedRange() == NSRange(location: expected.utf16.count, length: 0), "caret after first segment")
        mouse.stop()

        let original = "👋🏽开头，替换我。\n保留结尾。"
        let firstRange = (original as NSString).range(of: "替换我")
        editor.testField.string = original
        editor.testField.setSelectedRange(firstRange)
        begin()
        source.send(samples)
        editor.commit()
        check(dictation.status == .listening(.middle), "cannot confirm an unfinished draft")
        dictation.release(at: bubble.targets!.cancel.center)
        check(dictation.status == .editing && editor.testField.string == original, "cancel only current segment")
        check(editor.testField.selectedRange() == firstRange, "cancel retains selection")
        begin()
        source.send(samples)
        editor.cancel()
        check(dictation.status == .editing && source.ends == 1, "Esc during dictation keeps draft")
        begin()
        source.send(silence(rate: engine.rate))
        dictation.release(at: anchor)
        try await wait("silence inside draft") { dictation.status == .editing }
        check(editor.testField.string == original && editor.testField.selectedRange() == firstRange, "silence leaves selection intact")
        begin()
        source.sink.finish(throwing: DictationFailure.interrupted)
        try await wait("interrupted editor recording") { dictation.status == .editing }
        check(editor.testField.string == original && editor.testCanConfirm, "interruption retains earlier edits")

        begin()
        source.send(samples)
        dictation.release(at: bubble.targets!.write.center)
        try await wait("explicit write in draft") { dictation.status == .editing }
        let updated = (original as NSString).replacingCharacters(in: firstRange, with: expected)
        check(editor.testField.string == updated, "replace draft selection only")
        begin()
        source.send(samples)
        dictation.release(at: bubble.targets!.edit.center)
        try await wait("edit just new segment") { dictation.status == .editing }
        let combined = original.replacingOccurrences(of: "替换我", with: expected + expected)
        check(editor.testField.string == combined, "several dictations accumulate in same editor")
        check(editor.testField.selectedRange() == NSRange(location: firstRange.location + expected.utf16.count,
                                                        length: expected.utf16.count), "select last segment for correction")
        let probesAfterDraft = await input.probes
        check(probeCount == probesAfterDraft, "no external focus checks from editor")
        check(board.changeCount == before, "draft untouched clipboard until confirmed")
        editor.commit()
        check(board.changeCount == before + 1 && board.string(forType: .string) == combined, "confirm copies combined text once")

        begin()
        source.send(samples)
        dictation.finish(.edit)
        try await wait("edit before screen lock") { dictation.status == .editing }
        begin()
        source.send(samples)
        dictation.cancel(silent: true)
        check(dictation.status == .idle && !editor.isEditing && editor.testField.string.isEmpty, "screen lock clears active supplement")
        check(board.changeCount == before + 1 && bubble.testState == nil, "screen lock leaves clipboard alone")
    }
}
