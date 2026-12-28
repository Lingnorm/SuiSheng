import AppKit
import ApplicationServices

@main @MainActor struct VerifyElectron {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func main() async {
        guard AXIsProcessTrusted() else {
            print("此项独立测试需要已有辅助功能权限的终端。未请求权限。")
            exit(77)
        }
        do { try await check() }
        catch { print("FAIL", error); exit(1) }
    }

    static func check() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        child.arguments = [CommandLine.arguments[2]]
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }

        // The real input code can only inspect or write to the fixture we spawned.
        let pid = child.processIdentifier
        let reader = FocusedInput(frontmost: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid ? pid : nil
        })
        let editor = TranscriptEditor()
        defer { editor.dismiss() }
        func send(_ command: String) throws -> String {
            try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
            var line = Data()
            while let data = try output.fileHandleForReading.read(upToCount: 1), let byte = data.first {
                if byte == 10 { return String(decoding: line, as: UTF8.self) }
                line.append(byte)
            }
            throw Failure("fixture closed during \(command)")
        }
        func value() throws -> String {
            try JSONDecoder().decode(String.self, from: Data(try send("value").utf8))
        }
        func load(_ name: String) async throws {
            guard try send(name) == "ready" else { throw Failure("fixture did not load \(name)") }
            try await Task.sleep(for: .milliseconds(140))
            guard child.isRunning, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            else { throw Failure("test window lost focus") }
        }
        func target(_ name: String) async throws -> WriteDestination {
            try await load(name)
            for _ in 0..<35 {
                let result = await reader.probe()
                if let field = result.destination { return field }
                if result.access == .needsPermission { throw Failure("test lost accessibility permission") }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Failure("no caret in \(name)")
        }
        func expected(_ name: String, _ text: String) -> String {
            switch name {
            case "empty", "emptyRich", "cmEmpty": return text
            case "caret", "cmCaret": return "前\(text)🙂后"
            case "cmLines": return "首行\n前\(text)后\n尾行"
            default: return "前\(text)后"
            }
        }

        for name in ["field", "area", "search", "caret", "empty", "rich", "emptyRich", "richBox",
                     "nested", "plain", "cm", "cmLines", "cmEmpty", "cmCaret"] {
            let field = try await target(name)
            let text: String
            switch name {
            case "area": text = String(repeating: "很长的一段文字。", count: 100)
            case "cmLines", "richBox": text = "第一行。\n下一行。"
            default: text = "中文 Test 👩🏽‍💻"
            }
            let result = await field.insert(text)
            guard !field.isWeChat, result == .confirmed, try value() == expected(name, text)
            else { throw Failure("wrong \(name) insertion or caret, \(result)") }
            print("PASS inserted", name)
        }

        for name in ["deferred", "rerender", "discarded"] {
            let field = try await target(name)
            let text = "这是一条评论！"
            let outcome = await field.insert(text)
            let expectedOutcome: WriteOutcome = name == "deferred" ? .confirmed : .sentUnverified
            let expectedText = name == "discarded" ? "前🙂后" : expected(name, text)
            guard outcome == expectedOutcome, try value() == expectedText, try send("attempts") == "1"
            else { throw Failure("unexpected web input or duplicate in \(name): \(outcome)") }
            print("PASS one dispatch despite web changes", name, outcome)
        }

        for name in ["field", "area", "caret", "empty", "rich", "nested", "cm", "cmCaret", "cmEmpty",
                     "deferred", "rerender", "discarded"] {
            let field = try await target(name)
            let result = await field.deleteBackward()
            let empty = name == "empty" || name == "cmEmpty"
            let ambiguous = name == "discarded" || name == "rerender"
            let expected: DeletionOutcome = empty ? .atStart : ambiguous ? .unverified : .deleted
            let text = empty ? "" : name == "discarded" ? "前🙂后" :
                (["caret", "cmCaret"].contains(name) ? "🙂后" : "前后")
            let actual = try value()
            guard result == expected, actual == text else {
                throw Failure("backspace in \(name) returned \(result), text=\(actual)")
            }
            if !name.hasPrefix("cm") {
                guard try send("attempts") == (empty ? "0" : "1") else { throw Failure("repeated delete in \(name)") }
            }
            print("PASS backspace", name, result)
        }
        for name in ["empty", "field", "cm"] {
            let field = try await target(name)
            guard await field.insert(" ") == .confirmed, try value() == expected(name, " ")
            else { throw Failure("space in \(name)") }
            print("PASS literal space", name)
        }
        let blank = try await target("empty")
        guard await blank.insert(" ") == .confirmed, let second = await reader.probe().destination,
              await second.insert(" ") == .confirmed, try value() == "  ", try send("attempts") == "2"
        else { throw Failure("two separate spaces became punctuation") }
        print("PASS two consecutive spaces in one field")
        guard let third = await reader.probe().destination else { throw Failure("missing second caret") }
        let pending = Task { await third.insert(" ") }
        try await Task.sleep(for: .milliseconds(45))
        guard try send("move") == "ready", await pending.value == .unconfirmed,
              try value() == "  ", try send("attempts") == "2"
        else { throw Failure("stale space after caret changed") }
        print("PASS delayed space rechecks caret")

        for name in ["cm", "cmCaret", "cmLines", "richBox", "field"] {
            let field = try await target(name)
            var completed = false
            editor.onWritten = { _, result in
                completed = result == .confirmed
                editor.dismiss()
            }
            editor.present("初稿", at: CGPoint(x: 560, y: 150), focus: .editable(field))
            for _ in 0..<25 {
                if editor.testCanWrite { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            guard editor.testCanWrite else { throw Failure("lost original field during editing \(name)") }
            let text = "核对过的文字✍️"
            editor.testField.selectAll(nil)
            editor.testField.insertText(text, replacementRange: editor.testField.selectedRange())
            editor.writeBack()
            for _ in 0..<70 {
                if !editor.testIsWriting { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard completed, try value() == expected(name, text)
            else { throw Failure("edit and write failed for \(name)") }
            print("PASS edited and inserted", name)
        }
        for name in ["button", "readonly", "disabled", "password", "areaRO", "page", "box", "richRO", "cmRO"] {
            try await load(name)
            let result = await reader.probe()
            guard result.access == .noTarget else { throw Failure("noneditable \(name) was \(result.access)") }
            print("PASS disabled", name)
        }
        for (name, change) in [("field", "field"), ("cm", "move"), ("cm", "richBox")] {
            let original = try await target(name)
            try await load(change)
            guard !(await original.isCurrent()), await original.deleteBackward() == .unavailable,
                  await original.insert("错误") == .unconfirmed,
                  try value() == "前🙂后" else { throw Failure("stale \(name) after \(change)") }
            print("PASS stale destination rejected", name, change)
        }
        for change in ["move", "field"] {
            let original = try await target("cm")
            editor.present("保留这份草稿", at: CGPoint(x: 560, y: 150), focus: .editable(original))
            for _ in 0..<25 {
                if editor.testCanWrite { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            guard editor.testCanWrite else { throw Failure("editor has no destination") }
            try await load(change)
            for _ in 0..<25 {
                if !editor.testCanWrite { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            editor.writeBack()
            guard !editor.testCanWrite, !editor.testIsWriting, editor.testField.string == "保留这份草稿",
                  try value() == "前🙂后" else { throw Failure("stale target in editor after \(change)") }
            editor.dismiss()
            print("PASS editing rejects changed target", change)
        }
        guard try send("returns") == "0" else { throw Failure("unexpected Enter event") }
        print("PASS no Enter events")
    }
}
