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
        for name in ["field", "area", "search", "caret", "readonly", "password", "button",
                     "webField", "webArea", "webRich", "webReadOnly", "webPassword"] {
            let result = try await target(name)
            guard child.isRunning, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            else { throw Failure("test window lost focus") }
            if ["button", "password", "readonly", "webReadOnly", "webPassword"].contains(name) {
                guard result.access == .noTarget else { throw Failure("\(name) must be disabled") }
                print("PASS disabled", name)
                continue
            }
            guard case let .editable(insert) = result else { throw Failure("expected writable \(name)") }
            let text = name == "webArea" ? String(repeating: "长段听写", count: 40) : "中文 Test 👩🏽‍💻"
            let confirmed = await insert(text)
            let value = try send("value")
            let expected = name == "caret" ? "前\(text)🙂后" : "前\(text)后"
            guard confirmed, value == expected else {
                throw Failure("\(name) wrong result, confirmed=\(confirmed), text=\(value)")
            }
            print("PASS inserted", name)
            if name == "caret" {
                guard case let .editable(same) = await reader.probe(), try send("move") == "ready",
                      !(await same("错误")), try send("value") == value else { throw Failure("stale caret") }
                print("PASS changed caret rejected")
            }
            if name == "area" || name == "field" {
                guard try send(name) == "ready" else { throw Failure("fixture reset") }
                guard case let .editable(previous) = await reader.probe(), try send("field") == "ready",
                      !(await previous("错误")), try send("value") == "前🙂后" else { throw Failure("stale element") }
                print("PASS changed field rejected")
            }
        }
    }
}
