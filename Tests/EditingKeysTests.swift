import AppKit
import Speech

private actor EditingInput {
    private var revision = 0
    private var target = DeletionTarget.previousCharacter
    private var outcome = DeletionOutcome.deleted
    private(set) var attempts = 0
    private(set) var writes: [String] = []

    func change(to target: DeletionTarget, outcome: DeletionOutcome = .deleted) {
        revision += 1
        self.target = target
        self.outcome = outcome
    }

    func probe() -> InputFocus {
        let captured = revision
        return .editable(.init(isWeChat: target == .unavailable,
            isCurrent: { [self] in await revision == captured },
            insert: { [self] text in await write(text, captured) },
            deletionTarget: target, deleteBackward: { [self] in await delete(captured) }))
    }

    private func write(_ text: String, _ captured: Int) -> WriteOutcome {
        guard captured == revision else { return .unconfirmed }
        writes.append(text)
        return .confirmed
    }

    private func delete(_ captured: Int) -> DeletionOutcome {
        guard captured == revision else { return .unavailable }
        if target == .atStart { return .atStart }
        attempts += 1
        return outcome
    }
}

extension Suite {
    static func editingKeys() {
        check(PaletteSide.left.keys == [.space, .deleteBackward], "two editing keys in order")
        check(NSImage(systemSymbolName: "space", accessibilityDescription: nil) != nil &&
              NSImage(systemSymbolName: "delete.left", accessibilityDescription: nil) != nil, "both symbols available")
        check(BubbleFace.showSpaces(" 你好  世界  ") == "␣你好  世界␣␣", "only edge spaces are indicated")
        check(BubbleFace.showSpaces("   ") == "␣␣␣", "count repeated blank spaces once each")
        check(DeletionTarget(range: nil) == .unavailable &&
              DeletionTarget(range: NSRange(location: NSNotFound, length: 0)) == .unavailable, "unknown selection")
        check(DeletionTarget(range: NSRange(location: 0, length: 0)) == .atStart, "nothing before caret")
        check(DeletionTarget(range: NSRange(location: 0, length: 2)) == .selection, "selection first")
        check(DeletionTarget(range: NSRange(location: 5, length: 0)) == .previousCharacter, "caret in text")
        for char in ["字", "👩🏽‍💻", "🇨🇳", "e\u{301}", "。", " "] {
            let speech = "前" + char
            var edits = ManualEdits()
            edits.choose(.deleteBackward, after: speech)
            check(edits.applying(to: speech) == "前", "remove a single grapheme: \(char)")
            check(ManualEdits.ending(speech, with: .deleteBackward) == "前", "final single grapheme: \(char)")
        }
        var edits = ManualEdits()
        edits.choose(.deleteBackward, after: "")
        check(edits.isEmpty, "no synthetic negative text")
        edits.choose(.space, after: "")
        edits.choose(.space, after: "你")
        check(edits.applying(to: "你好吗") == " 你 好吗", "intentional leading and internal space")
        edits.choose(.space, after: "你")
        check(edits.applying(to: "你 好") == " 你  好", "auto space does not duplicate typed spaces")
        edits.choose(.deleteBackward, after: "你")
        check(edits.applying(to: "你") == " 你 ", "remove just the last space")
        edits.choose(.mark(.period), after: "你")
        check(edits.applying(to: "你？") == " 你。", "correct punctuation, preserve initial space")
        edits.choose(.deleteBackward, after: "你。")
        check(edits.applying(to: "你。好吗") == " 你好吗", "removed punctuation stays removed")
        edits.choose(.deleteBackward, after: "你")
        check(edits.applying(to: "你好吗") == " 好吗", "continued speech does not restore a deleted character")
        edits.choose(.space, after: "你")
        check(edits.applying(to: "你好吗") == "  好吗", "add space after deletion")
        edits = ManualEdits()
        edits.choose(.deleteBackward, after: "你，好")
        edits.choose(.mark(.period), after: "你，好")
        check(edits.applying(to: "你，好") == "你。", "replace punctuation revealed by a deletion")
        check(edits.applying(to: "你好") == "你。", "recognizer may remove an interior comma")
        edits.choose(.deleteBackward, after: "你，好")
        check(edits.applying(to: "你，好") == "你", "no doubled mark on undoing punctuation")
        edits = ManualEdits()
        edits.choose(.deleteBackward, after: "甲乙丙")
        check(edits.applying(to: "甲乙") == "甲乙", "shortened final does not delete the previous word")
        edits.choose(.deleteBackward, after: "甲乙丙")
        check(edits.applying(to: "甲乙丙丁") == "甲丁", "repeated deletion")
        check(ManualEdits.ending("甲 乙", with: .space) == "甲 乙 ", "literal terminal space")
        check(ManualEdits.ending(" 甲，  ", with: .mark(.question)) == " 甲？", "replace only terminal marks")
    }

    static func editingIntegration(engine: SpeechEngine, samples: [AnalyzerInput], expected: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(board.setString("原剪贴板", forType: .string), "private clipboard seeded")
        let before = board.changeCount
        let bubble = BubbleController()
        let input = EditingInput()
        var source: FixtureSource!
        let session = Dictation(bubble: bubble, pasteboard: board, focusProbe: { await input.probe() }) { _, sink, meter in
            source = FixtureSource(sink, meter: meter)
            return source
        }
        defer { session.cancel(silent: true) }
        let anchor = CGPoint(x: 500, y: 320)
        func begin(_ trigger: CaptureTrigger = .middle) async throws {
            session.begin(engine: engine, trigger: trigger, at: anchor)
            try await wait("editing targets ready") { bubble.testState?.writeAccess == .available }
        }
        func drop(_ key: PaletteKey) {
            let point = bubble.targets!.button(for: key).center
            session.drag(to: point)
            session.release(at: point)
            session.release(at: point)
        }
        func done(_ message: String, _ status: Dictation.Status = .idle) async throws {
            try await wait(message) { session.status == status }
            check(source.ends == 1, "one ended recording per action")
        }

        try await begin()
        drop(.space)
        try await done("standalone space")
        try await begin()
        bubble.testSelectKey(.space)
        check(session.status == .listening(.middle) && bubble.testState?.text == " ", "click keeps listening")
        drop(.space)
        try await done("same key click then release")
        try await begin()
        bubble.testSelectKey(.space)
        session.drag(to: anchor)
        drop(.space)
        try await done("returning to a key is a fresh action")
        try await begin()
        source.send(samples)
        drop(.space)
        try await done("append space to final speech")
        try await begin()
        source.send(samples)
        drop(.deleteBackward)
        try await done("late speech edits only this segment")
        let writes = await input.writes
        check(writes == [" ", " ", "  ", expected + " ", String(expected.dropLast())],
              "no doubled key, lost space or premature deletion")
        try await begin()
        bubble.testSelectMark(.comma)
        bubble.testSelectKey(.deleteBackward)
        check(session.status == .listening(.middle) && bubble.testState?.text == "", "empty segment after last deletion")
        drop(.deleteBackward)
        try await done("last character cannot spill into the field")
        check(bubble.testState?.title == "本段已清空", "no write for cleared segment")
        try await begin()
        bubble.testSelectKey(.space)
        drop(.deleteBackward)
        try await done("drop removes just the manual space")
        let deletedBefore = await input.attempts
        let writesAfterClear = await input.writes
        check(deletedBefore == 0 && writesAfterClear == writes, "neither empty replacement nor blind deletion")

        for target in [DeletionTarget.previousCharacter, .selection, .atStart, .unavailable] {
            await input.change(to: target)
            try await begin()
            let point = bubble.targets!.button(for: .deleteBackward).center
            session.drag(to: point)
            check(bubble.testHint == target.hint(for: .middle), "delete hover matches protected target")
            drop(.deleteBackward)
            try await done("blank deletion")
            let valid = target == .previousCharacter || target == .selection
            check(bubble.testState?.title == (valid ? "已删除" : "未删除"), "empty hold outcome")
        }
        await input.change(to: .selection, outcome: .unverified)
        try await begin(.menu)
        bubble.hover(at: bubble.targets!.button(for: .deleteBackward).center)
        check(bubble.testHint == "点击删除选中文字", "menu click explains selection deletion")
        bubble.testSelectKey(.deleteBackward)
        try await done("menu click finalizes a blank session once")
        check(!session.canRecover && bubble.testState?.title == "请核对输入框", "ambiguous delete never replays")
        await input.change(to: .selection)
        try await begin()
        drop(.deleteBackward)
        await input.change(to: .previousCharacter)
        try await done("reject selection changed while finalizing")
        check(bubble.testState?.title == "未删除", "never rebind")
        try await begin()
        drop(.deleteBackward)
        session.cancel()
        try await begin()
        source.sink.finish(throwing: DictationFailure.interrupted)
        drop(.deleteBackward)
        try await done("recognition interruption cannot delete")
        check(bubble.testState?.phase == .warning, "interruption warning")
        let deleted = await input.attempts
        check(deleted == 3, "two verified and one unverified dispatch, never retry")

        try await begin()
        session.finish(.edit)
        try await done("draft ready", .editing)
        let editor = session.editor!
        let field = editor.testField
        field.string = "甲👩🏽‍💻乙"
        let emoji = ("甲👩🏽‍💻" as NSString).length
        field.setSelectedRange(.init(location: emoji, length: 0))
        try await begin()
        drop(.deleteBackward)
        try await done("draft composed character", .editing)
        check(field.string == "甲乙", "only remove the grapheme before the draft cursor")
        field.undoManager?.undo()
        check(field.string == "甲👩🏽‍💻乙", "local deletion is undoable")
        field.setSelectedRange(.init(location: 0, length: emoji))
        try await begin()
        drop(.deleteBackward)
        try await done("draft selected text", .editing)
        check(field.string == "乙", "draft selection preferred")
        try await begin()
        drop(.deleteBackward)
        try await done("draft start", .editing)
        check(field.string == "乙" && bubble.testState?.title == "未删除", "start of draft protected")
        field.setSelectedRange(.init(location: 1, length: 0))
        try await begin()
        drop(.deleteBackward)
        field.setSelectedRange(.init(location: 0, length: 0))
        try await done("moved draft selection", .editing)
        check(field.string == "乙" && bubble.testState?.title == "未删除", "no delayed draft deletion")
        try await begin()
        drop(.space)
        try await done("insert draft space", .editing)
        check(field.string == " 乙", "space belongs to the draft")
        editor.cancel()
        let afterDraft = await input.attempts
        let draftWrites = await input.writes
        check(draftWrites == writes && afterDraft == deleted, "draft changes never escape")
        check(board.changeCount == before && board.string(forType: .string) == "原剪贴板", "preserve clipboard")
        try await begin()
        bubble.testSelectKey(.space)
        session.release(at: anchor)
        try await done("copy a deliberate space")
        check(board.string(forType: .string) == " ", "pasteboard contains no visible space marker")
    }
}
