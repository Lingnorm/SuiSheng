import AppKit
import ApplicationServices

@main @MainActor struct Verify {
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
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("controls")
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        let pid = child.processIdentifier
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        func send(_ command: String) throws -> String {
            try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
            var line = Data()
            while let data = try output.fileHandleForReading.read(upToCount: 1), let byte = data.first {
                if byte == 10 { return String(decoding: line, as: UTF8.self) }
                line.append(byte)
            }
            throw Failure("fixture closed during \(command)")
        }
        // Only the child created above can be examined or receive Unicode.
        let reader = FocusedInput(frontmost: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid ? pid : nil
        })
        let editor = TranscriptEditor()
        defer { editor.dismiss() }
        let simulatedChat = FocusedInput(frontmost: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid ? pid : nil
        }, isWeChat: { $0 == pid })
        func target(_ name: String) async throws -> InputFocus {
            let reply = try send(name)
            guard reply == "ready" else { throw Failure("\(name) did not load") }
            for _ in 0..<12 {
                let focus = await reader.probe()
                if case .editable = focus { return focus }
                try await Task.sleep(for: .milliseconds(55))
            }
            return .noTarget
        }
        for name in ["field", "area", "search", "caret", "readonly", "password", "button", "composer",
                     "webField", "webArea", "webRich", "webReadOnly", "webPassword"] {
            let result = try await target(name)
            guard child.isRunning, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            else { throw Failure("test window lost focus") }
            if ["button", "password", "readonly", "webReadOnly", "webPassword"].contains(name) {
                guard result.access == .noTarget else { throw Failure("\(name) must be disabled") }
                if name != "button" {
                    let safe = await simulatedChat.probe()
                    guard safe.access == .noTarget else { throw Failure("compatibility must reject \(name)") }
                }
                print("PASS disabled", name)
                continue
            }
            if name == "composer" {
                guard result.access == .noTarget else { throw Failure("unidentified apps cannot use compatibility mode") }
                guard let captured = await simulatedChat.probe().destination, captured.isWeChat else {
                    throw Failure("expected compatible composer")
                }
                guard captured.deletionTarget == .unavailable, await captured.deleteBackward() == .unavailable,
                      try send("value") == "前🙂后" else { throw Failure("no blind backspace in opaque window") }
                print("PASS no delete in opaque composer")
                guard await captured.insert("改动🙂") == .requestedInWeChat else { throw Failure("composer request failed") }
                try await Task.sleep(for: .milliseconds(160))
                guard try send("value") == "前改动🙂后" else { throw Failure("wrong composer insertion") }
                guard try send("composer") == "ready", let fresh = await simulatedChat.probe().destination
                else { throw Failure("reopen custom composer") }
                var requested = false
                editor.onWritten = { _, result in
                    requested = result == .requestedInWeChat
                    editor.dismiss()
                }
                editor.present("校对完成", at: CGPoint(x: 550, y: 250), focus: .editable(fresh))
                for _ in 0..<20 {
                    if editor.testCanWrite { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                editor.writeBack()
                for _ in 0..<70 {
                    if !editor.testIsWriting { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                try await Task.sleep(for: .milliseconds(160))
                guard requested, try send("value") == "前校对完成后" else { throw Failure("custom composer from editor") }
                guard try send("disablePaste") == "ready", !(await fresh.isCurrent()),
                      await fresh.insert("错误") == .unconfirmed,
                      try send("value") == "前校对完成后" else { throw Failure("disabled menu must prevent insertion") }
                print("PASS isolated custom composer and disabled paste command")
                continue
            }
            guard case let .editable(insert) = result else { throw Failure("expected writable \(name)") }
            let text = name == "webArea" ? String(repeating: "长段听写", count: 40) : "中文 Test 👩🏽‍💻"
            let confirmed = await insert.insert(text) == .confirmed
            let value = try send("value")
            let expected = name == "caret" ? "前\(text)🙂后" : "前\(text)后"
            guard confirmed, value == expected else {
                throw Failure("\(name) wrong result, confirmed=\(confirmed), text=\(value)")
            }
            print("PASS inserted", name)
            if ["field", "caret", "webField", "webRich"].contains(name) {
                let original = try await target(name)
                var completed = false
                editor.onWritten = { _, result in
                    completed = result == .confirmed
                    editor.dismiss()
                }
                editor.present("编辑前", at: CGPoint(x: 560, y: 150), focus: original)
                for _ in 0..<20 {
                    if editor.testCanWrite { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                guard editor.testCanWrite else { throw Failure("lost original input while editing \(name)") }
                editor.testField.selectAll(nil)
                editor.testField.insertText("修改后✍️", replacementRange: editor.testField.selectedRange())
                editor.writeBack()
                for _ in 0..<70 {
                    if !editor.testIsWriting { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                let written = try send("value")
                let updated = name == "caret" ? "前修改后✍️🙂后" : "前修改后✍️后"
                guard completed, written == updated else {
                    throw Failure("edit and write failed for \(name), confirmed=\(completed), value=\(written)")
                }
                print("PASS edited text inserted at original selection", name)
            }
            if name == "caret" {
                let beforeMove = try send("value")
                guard case let .editable(same) = await reader.probe(), try send("move") == "ready",
                      !(await same.isCurrent()), await same.deleteBackward() == .unavailable,
                      await same.insert("错误") == .unconfirmed,
                      try send("value") == beforeMove else { throw Failure("stale caret") }
                print("PASS changed caret rejected")
            }
            if name == "area" || name == "field" {
                guard try send(name) == "ready" else { throw Failure("fixture reset") }
                guard case let .editable(previous) = await reader.probe(), try send("field") == "ready",
                      !(await previous.isCurrent()), await previous.deleteBackward() == .unavailable,
                      await previous.insert("错误") == .unconfirmed,
                      try send("value") == "前🙂后" else { throw Failure("stale element") }
                print("PASS changed field rejected")
            }
        }
        for name in ["field", "area", "search", "caret", "emojiCaret", "start", "webField", "webArea", "webRich"] {
            guard let field = try await target(name).destination else { throw Failure("no selection for \(name)") }
            let result = await field.deleteBackward()
            let expected = name == "start" ? "前🙂后" : name == "caret" ? "🙂后" : "前后"
            let value = try send("value")
            guard result == (name == "start" ? .atStart : .deleted), value == expected
            else { throw Failure("backspace in \(name) returned \(result), text=\(value)") }
            print("PASS backspace", name, field.deletionTarget)
        }
        for name in ["field", "webArea"] {
            guard let field = try await target(name).destination, await field.insert(" ") == .confirmed,
                  try send("value") == "前 后" else { throw Failure("space in \(name)") }
            print("PASS literal space", name)
        }
    }
}
