import AppKit
import Speech

private actor UnverifiedInput {
    private(set) var attempts: [String] = []
    func focus() -> InputFocus {
        .editable(.init(isWeChat: false, isCurrent: { true },
                        insert: { [self] text in await record(text) }))
    }
    private func record(_ text: String) -> WriteOutcome {
        attempts.append(text)
        return .sentUnverified
    }
}

extension Suite {
    static func manualMarks() {
        check(PunctuationMark.allCases.map(\.rawValue).joined() == "，。？！", "four manual marks in order")
        var manual = ManualEdits()
        for phrase in ["逗号", "句号", "问号", "感叹号", "我想知道逗号和句号的区别", "6号", "向他问好"] {
            var speech = Transcript()
            speech.receive(phrase, final: true)
            check(manual.applying(to: speech.text) == phrase, "no spoken command conversion")
        }
        check(manual.isEmpty && manual.applying(to: "") == "", "empty holds stay empty")
        manual.choose(.mark(.comma), after: "你好")
        check(manual.applying(to: "你好。") == "你好，", "manual punctuation wins over automatic end")
        check(manual.applying(to: "你好，明天见。") == "你好，明天见。", "no duplicate after recognition update")
        manual.choose(.mark(.question), after: "你好，明天见")
        check(manual.applying(to: "你好明天见。") == "你好，明天见？", "two punctuation anchors")
        manual.choose(.mark(.exclamation), after: "你好明天见！")
        check(manual.applying(to: "你好明天见") == "你好，明天见！", "same boundary corrects the mark")
        check(manual.applying(to: "你好明天") == "你好，明天！", "shortened final still has final mark")
        manual = ManualEdits()
        manual.choose(.mark(.period), after: "开发👩🏽‍💻")
        check(manual.applying(to: "开发👩🏽‍💻，继续") == "开发👩🏽‍💻。继续", "grapheme-safe placement")
        check(ManualEdits.ending("下午 3:00 见。", with: .mark(.question)) == "下午 3:00 见？",
              "release changes only terminal punctuation")
        check(ManualEdits.ending("得分 9.5", with: .mark(.exclamation)) == "得分 9.5！", "preserve decimals")
    }

    private static func punctuationWrites(engine: SpeechEngine, samples: [AnalyzerInput], expected: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(board.setString("保留剪贴板", forType: .string), "seed private board")
        let before = board.changeCount
        let bubble = BubbleController()
        let target = FixtureInput()
        var source: FixtureSource!
        let dictation = Dictation(bubble: bubble, pasteboard: board, focusProbe: { await target.probe() }) { _, sink, meter in
            source = FixtureSource(sink, meter: meter)
            return source
        }
        let anchor = CGPoint(x: 500, y: 360)
        func begin() async throws {
            dictation.begin(engine: engine, trigger: .middle, at: anchor)
            try await wait("punctuation sees the editable field") { bubble.testState?.writeAccess == .available }
        }
        func checkClipboard() {
            check(board.changeCount == before && board.string(forType: .string) == "保留剪贴板",
                  "punctuation never changes clipboard ownership or contents")
        }

        await target.change(.available)
        var results: [String] = []
        for mark in PunctuationMark.allCases {
            try await begin()
            let box = bubble.targets!.button(for: mark)
            dictation.drag(to: box.center)
            check(bubble.testHover == .key(.mark(mark)) && bubble.testHint == "松开加\(mark.name)并写入",
                  "hover describes a direct write")
            let prior = await target.writes
            check(prior == results && source.ends == 0, "hover alone changes nothing")
            dictation.release(at: box.center)
            dictation.release(at: box.center)
            try await wait("drop on a symbol") { dictation.status == .idle }
            results.append(mark.rawValue)
            let writes = await target.writes
            check(writes == results && bubble.testState?.phase == .written && source.ends == 1,
                  "standalone symbol inserted exactly once")
            checkClipboard()
        }

        try await begin()
        bubble.testMovePalette(to: .init(x: 24, y: 80))
        dictation.drag(to: bubble.targets!.button(for: .period).center)
        source.send(samples)
        dictation.release(at: bubble.targets!.button(for: .question).center)
        try await wait("release mark applied after speech finalization") { dictation.status == .idle }
        results.append(ManualEdits.ending(expected, with: .mark(.question)))
        let final = await target.writes
        check(final == results && bubble.testState?.text == results.last,
              "the final release position wins even before the first partial")
        checkClipboard()

        for access in [WriteAccess.needsPermission, .preparing, .noTarget] {
            try await begin()
            let drop = bubble.targets!.button(for: .exclamation).center
            dictation.drag(to: drop)
            await target.change(access)
            try await wait("target unavailable during hold") { bubble.testState?.writeAccess == access }
            check(bubble.testHint.contains("松开暂存") && bubble.action(at: drop) == .key(.mark(.exclamation)),
                  "unavailable release cannot become a copy")
            if access == .noTarget { source.send(samples) }
            dictation.release(at: drop)
            await target.change(.available)
            try await wait("unavailable punctuation release stops listening") { dictation.canRecover }
            let retained = access == .noTarget ? ManualEdits.ending(expected, with: .mark(.exclamation)) : "！"
            check(bubble.reviewText == retained && bubble.testState?.title == access.unavailableReason,
                  "keep the marked result without binding a new field")
            checkClipboard()
        }

        try await begin()
        source.send(samples)
        dictation.release(at: bubble.targets!.button(for: .comma).center)
        await target.change(.available)
        try await wait("old selection invalidated during finalization") { dictation.canRecover }
        check(bubble.reviewText == ManualEdits.ending(expected, with: .mark(.comma)) &&
              bubble.testState?.title == "未能写入", "moved selection preserves the text for recovery")
        let unchanged = await target.writes
        check(unchanged == results, "no stale write or retry in a different field")
        checkClipboard()
        dictation.cancel(silent: true)

        try await begin()
        bubble.testSelectMark(.comma)
        dictation.drag(to: bubble.targets!.button(for: .question).center)
        dictation.release(at: anchor)
        try await wait("ordinary release after a click") { dictation.status == .idle }
        let afterCopy = await target.writes
        check(afterCopy == results && board.changeCount == before + 1 && board.string(forType: .string) == "，",
              "moving off the mark preserves ordinary release behavior")
    }

    static func punctuationIntegration(engine: SpeechEngine, samples: [AnalyzerInput], expected: String) async throws {
        try await punctuationWrites(engine: engine, samples: samples, expected: expected)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bubble = BubbleController()
        let target = UnverifiedInput()
        var source: FixtureSource!
        let dictation = Dictation(bubble: bubble, pasteboard: board, focusProbe: { await target.focus() }) { _, sink, meter in
            source = FixtureSource(sink, meter: meter)
            return source
        }
        let anchor = CGPoint(x: 500, y: 360)
        func begin(_ trigger: CaptureTrigger = .middle) {
            dictation.begin(engine: engine, trigger: trigger, at: anchor)
        }
        let before = board.changeCount
        begin(.menu)
        bubble.testSelectMark(.comma)
        check(dictation.status == .listening(.menu) && source.ends == 0 && bubble.testState?.text == "，",
              "click while listening leaves the stream open")
        bubble.testSelectMark(.period)
        bubble.onAction(.edit)
        try await wait("edit manual mark") { dictation.status == .editing }
        let editor = dictation.editor!
        check(editor.testField.string == "。", "explicit mark survives edit")
        editor.testField.string = "原文"
        editor.testField.setSelectedRange(NSRange(location: 1, length: 0))
        begin()
        dictation.drag(to: bubble.targets!.button(for: .exclamation).center)
        check(bubble.testHint == "松开加感叹号并插入", "draft release is local")
        dictation.release(at: bubble.targets!.button(for: .exclamation).center)
        try await wait("supplement the draft with a symbol") { dictation.status == .editing }
        check(editor.testField.string == "原！文" && board.changeCount == before, "insert only at draft caret")
        editor.cancel()
        begin()
        bubble.onAction(.key(.mark(.comma)))
        dictation.cancel()
        check(board.changeCount == before, "cancel discards a pending symbol")
        begin()
        try await wait("mock web input ready") { bubble.testState?.writeAccess == .available }
        source.send(samples)
        dictation.release(at: bubble.targets!.button(for: .question).center)
        try await wait("unverified write opens a passive review") { dictation.canRecover }
        let submitted = ManualEdits.ending(expected, with: .mark(.question))
        check(!editor.isEditing && bubble.testState?.title == "请核对输入框" && bubble.reviewText == submitted,
              "no automatic editor or leaked punctuation")
        let attempts = await target.attempts
        check(attempts == [submitted] && board.changeCount == before, "one attempt with untouched clipboard")
        bubble.hide()
        dictation.recoverDraft()
        check(editor.isEditing && editor.testField.string == submitted && !editor.testCanWrite && !dictation.canRecover,
              "recover after the bubble disappears, without replaying")
        editor.cancel()
        begin()
        try await wait("original web field ready for editing") { bubble.testState?.writeAccess == .available }
        bubble.testSelectMark(.period)
        bubble.onAction(.edit)
        try await wait("editable draft with original destination") { editor.isEditing && editor.testCanWrite }
        editor.testField.string = "编辑后的文字！"
        editor.writeBack()
        try await wait("the web field did not confirm the edited text") { dictation.canRecover }
        let afterEdit = await target.attempts
        check(!editor.isEditing && afterEdit == [submitted, "编辑后的文字！"] && board.changeCount == before,
              "an unverified edit never reopens or writes a second time")
        bubble.onAction(.edit)
        check(editor.isEditing && editor.testField.string == "编辑后的文字！" && !editor.testCanWrite,
              "explicit edit restores the latest version")
        editor.cancel()
        for recover in ["copy", "next", "lock"] {
            begin()
            try await wait("one more unverified input") { bubble.testState?.writeAccess == .available }
            bubble.onAction(.key(.mark(.question)))
            bubble.onAction(.write)
            try await wait("manual mark is recoverable") { dictation.canRecover }
            if recover == "copy" {
                bubble.onAction(.copy)
                bubble.onAction(.copy)
                check(board.string(forType: .string) == "？" && board.changeCount == before + 1, "copy on request only")
            } else if recover == "next" {
                begin()
                dictation.cancel()
            } else {
                dictation.cancel(silent: true)
                check(bubble.testState == nil, "lock also clears passive feedback")
            }
            check(!dictation.canRecover, "no retained text after \(recover)")
        }
        let all = await target.attempts
        check(all == afterEdit + ["？", "？", "？"], "no replay after unverified writes")
    }
}
