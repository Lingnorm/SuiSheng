import AppKit
import Speech

/// Only this isolated fixture can receive the suite's transcripts.
actor FixtureInput {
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
        case .preparing: return .preparing
        case .noTarget: return .noTarget
        case .available:
            let expected = identity
            return .editable(WriteDestination(
                isWeChat: false,
                isCurrent: { [self] in await identity == expected },
                insert: { [self] text in await write(text, expected: expected) ? .confirmed : .unconfirmed }
            ))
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
        let controller = ApplicationController()
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        check(menu.items.filter { $0.title == "关于我" && $0.action != nil }.count == 1, "one About entry in menu")
        check(AboutView.slogan == "我们的工作将写在Mac的历史上，但是我现在急需 ¥6吃一张鸡蛋灌饼。", "exact original slogan")
        let picture = NSImage(contentsOfFile: "Resources/Appreciation.jpg")
        check(picture?.isValid == true, "appreciation code resource is readable")
        check(WeChatInput.supports("com.tencent.xinWeChat") && WeChatInput.supports("com.tencent.xinWeChat.dual"),
              "WeChat bundle IDs")
        check(!WeChatInput.supports(nil) && !WeChatInput.supports("com.tencent.xinWeChat.helper"),
              "no fallback outside the supported apps")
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
        check(!editor.testCanWrite, "no original focus leaves write disabled")
        editor.writeBack()
        check(editor.isEditing && !editor.testIsWriting, "disabled click keeps the draft")
        let field = editor.testField
        field.setSelectedRange(.init(location: 1, length: 2))
        checkEditorAppearance(editor)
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
        try await draftDestinations()
    }

    private static func checkEditorAppearance(_ editor: TranscriptEditor) {
        let field = editor.testField
        guard let scroll = field.enclosingScrollView else { fatalError("missing draft scroll view") }
        check(scroll.drawsBackground && !field.drawsBackground, "one background covers the entire draft")
        let text = field.string
        let selection = field.selectedRange()
        defer { editor.testWindow.appearance = nil }
        // The app keeps the same editor alive across system appearance changes.
        for name in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
            editor.testWindow.appearance = NSAppearance(named: name)
            check(field.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name,
                  "draft inherits window appearance")
            field.effectiveAppearance.performAsCurrentDrawingAppearance {
                check(scroll.contentView.backgroundColor.usingColorSpace(.sRGB) ==
                      NSColor.textBackgroundColor.usingColorSpace(.sRGB), "draft background follows \(name.rawValue)")
                check(field.textColor?.usingColorSpace(.sRGB) == NSColor.textColor.usingColorSpace(.sRGB),
                      "draft text follows \(name.rawValue)")
            }
            check(field.string == text && field.selectedRange() == selection, "appearance preserves draft and selection")
        }
    }

    private static func draftDestinations() async throws {
        let editor = TranscriptEditor()
        let input = FixtureInput()
        let anchor = CGPoint(x: 400, y: 290)
        let draft = "这是一份修改后的草稿。"
        await input.change(.available)
        editor.present(draft, at: anchor, focus: await input.probe())
        try await wait("original field available to editor") { editor.testCanWrite }
        let buttons = editor.testContent.subviews.compactMap { $0 as? NSButton }
        check(buttons.map(\.title) == ["取消", "复制", "写入"], "three distinct buttons in draft")
        check(buttons.allSatisfy { $0.frame.minY == 10 && $0.frame.maxX <= editor.testWindow.frame.width },
              "draft buttons aligned within window")
        let field = editor.testField
        let current = NSRange(location: NSNotFound, length: 0)
        field.setMarkedText("hao", selectedRange: .init(location: 3, length: 0), replacementRange: current)
        check(field.hasMarkedText() && !editor.testCanConfirm && !editor.testCanWrite,
              "unfinished input method composition disables copy and write")
        field.insertText("好", replacementRange: current)
        check(field.string == draft + "好" && editor.testCanConfirm && editor.testCanWrite,
              "committing a candidate restores draft actions")
        field.selectAll(nil)
        field.insertText("   ", replacementRange: field.selectedRange())
        check(!editor.testCanWrite && !editor.testCanConfirm, "blank draft cannot be written or copied")
        field.selectAll(nil)
        field.insertText(draft, replacementRange: field.selectedRange())
        check(editor.testCanWrite, "typing enables write when target is still valid")
        _ = editor.receive("待插入", at: nil, select: false)
        check(!editor.testCanWrite, "resolve a pending segment before submitting a draft")
        field.setMarkedText("wo", selectedRange: .init(location: 2, length: 0), replacementRange: current)
        editor.commit()
        check(!editor.testCanConfirm && editor.testPending == "待插入", "composition protects pending dictation")
        field.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: current)
        check(field.string == draft && editor.testCanConfirm && !editor.testCanWrite,
              "cancelling composition restores insert without enabling write")
        editor.cancel()
        await input.change(.available)
        try await wait("different input disables draft write") { !editor.testCanWrite }
        check(editor.isEditing && editor.testCanConfirm, "changed destination leaves copy available")
        editor.present(draft, at: anchor, focus: await input.probe())
        try await wait("fresh draft has a target") { editor.testCanWrite }
        editor.writeBack()
        await input.change(.noTarget)
        try await wait("focus vanished at click") { !editor.testIsWriting }
        check(editor.isEditing && editor.testField.string == draft && !editor.testCanWrite &&
              editor.testNote.contains("未确认写入"), "failed write restores draft and prevents duplicates")
        await input.change(.available)
        editor.present(draft, at: anchor, focus: await input.probe())
        try await wait("ready before lock") { editor.testCanWrite }
        editor.writeBack()
        editor.dismiss()
        try await Task.sleep(for: .milliseconds(110))
        let writes = await input.writes
        check(writes.isEmpty && !editor.isEditing, "dismiss before target handoff prevents submission")
        let chat = WriteDestination(isWeChat: true, isCurrent: { true }, insert: { _ in .requestedInWeChat })
        editor.present(draft, at: anchor, focus: .editable(chat))
        try await wait("WeChat editor indication") { editor.testNote.contains("微信") && editor.testCanWrite }
        editor.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        check(!editor.testCanWrite, "leaving the editor invalidates a window-only WeChat target")
        editor.dismiss()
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
        check(bubble.testState?.writeAccess == .preparing && bubble.testState?.hint == "正在获取输入框…",
              "the first frame distinguishes pending focus from an absent input")
        try await wait("permission state appears") { bubble.testState?.writeAccess == .needsPermission }
        check(!bubble.testPanel.ignoresMouseEvents && !bubble.testPanel.canBecomeKey, "passive but clickable during hold")
        let target = bubble.targets!.write.center
        dictation.drag(to: target)
        check(bubble.testHover == .copy && bubble.testOverDisabledWrite, "disabled target explains why without highlighting")
        bubble.onAction(.write)
        check(dictation.status == .listening(.middle) && source.ends == 0, "click on disabled write does nothing")
        await input.change(.preparing)
        try await wait("web editor is warming up") { bubble.testState?.writeAccess == .preparing }
        check(bubble.testState?.hint.contains("正在获取输入框") == true && bubble.action(at: target) == .copy,
              "pending focus is visible but cannot write")
        bubble.onAction(.write)
        check(dictation.status == .listening(.middle) && source.ends == 0, "wait for a real web caret")
        await input.change(.available)
        try await wait("focused field enables write") { bubble.testState?.writeAccess == .available }
        check(bubble.testHover == .write && !bubble.testOverDisabledWrite, "stationary pointer follows focus readiness")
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
        try await wait("moved focus keeps transcript without taking focus") { dictation.canRecover }
        check(dictation.status == .idle && dictation.editor?.isEditing != true &&
              bubble.reviewText == expected && bubble.testState?.phase == .writeReview &&
              bubble.testState?.title == "未能写入", "nonactivating recovery for a changed field")
        bubble.onAction(.edit)
        try await wait("explicit edit restores transcript") { dictation.status == .editing }
        let editor = dictation.editor!
        check(editor.testNote.contains("未确认写入") && editor.testField.string == expected, "preserve whole result on write failure")
        let afterChange = await input.writes
        check(afterChange == all && board.changeCount == before, "never redirect to another control")
        editor.cancel()

        begin()
        try await wait("choose destination before editing") { bubble.testState?.writeAccess == .available }
        source.send(samples)
        dictation.release(at: bubble.targets!.edit.center)
        try await wait("write back from editor") { dictation.status == .editing && editor.testCanWrite }
        editor.testField.selectAll(nil)
        editor.testField.insertText("改过的第一行。\n", replacementRange: editor.testField.selectedRange())
        begin()
        check(!editor.testCanWrite, "no submission while supplement is recording")
        source.send(samples)
        dictation.release(at: anchor)
        try await wait("still bound after editor dictation") { dictation.status == .editing && editor.testCanWrite }
        editor.writeBack()
        editor.commit()
        editor.writeBack()
        try await wait("write edited text exactly once") { dictation.status == .idle }
        let updatedWrites = await input.writes
        check(updatedWrites == all + ["改过的第一行。\n" + expected], "full edited and supplemented draft delivered once")
        check(board.changeCount == before && bubble.testState?.phase == .written, "write from editor leaves clipboard alone")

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

        bubble.show(.init(phase: .weChatReview, title: "请核对微信输入框", text: combined))
        check(board.changeCount == before + 1 && !bubble.testPanel.ignoresMouseEvents,
              "WeChat review is clickable and leaves clipboard intact")
        bubble.onAction(.copy)
        bubble.onAction(.copy)
        check(board.changeCount == before + 2 && board.string(forType: .string) == combined,
              "optional recovery copies all text once")
        check(bubble.reviewText == nil && bubble.testPanel.ignoresMouseEvents, "recovery expires after copy")
        bubble.hide()
    }
}
