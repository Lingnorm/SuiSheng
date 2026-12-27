import AppKit

extension Suite {
    @MainActor private final class Input {
        var point = CGPoint(x: 77, y: 225)
        var starts = 0
        var ends = 0
        var restored: [CGEvent] = []
    }

    static func protection() async throws {
        let input = Input()
        let monitor = MouseMonitor(readDown: { true }, readPoint: { input.point })
        monitor.duration = { .quick }
        monitor.didBegin = { input.starts += 1 }
        monitor.didEnd = { _ in input.ends += 1 }
        // These events never enter the system event stream. The replay closure
        // records events in memory so a test cannot click on another application.
        func dispatch(_ type: CGEventType, _ button: CGMouseButton = .center) -> Bool {
            let cg = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: input.point,
                             mouseButton: button)!
            return monitor.filter(type, event: cg) { event in input.restored.append(event) }
        }
        check(dispatch(.otherMouseDown, CGMouseButton(rawValue: 4)!), "pass side clicks through")
        check(!dispatch(.otherMouseDown), "delay middle down")
        check(dispatch(.otherMouseUp), "pass short release")
        check(input.restored.count == 1 && input.restored[0].type == .otherMouseDown,
              "restore original short down")
        check(input.restored[0].location == input.point, "preserve original click coordinates")
        check(!dispatch(.otherMouseDown), "second press")
        input.point.x += 4
        check(!dispatch(.otherMouseDragged), "ignore small movements")
        input.point.x += 21
        check(dispatch(.otherMouseDragged), "drag is passed")
        check(input.restored.count == 2, "drag gets original middle down before moving")
        check(dispatch(.otherMouseUp), "normal drag ends")
        try await Task.sleep(for: .milliseconds(275))
        check(input.starts == 0, "ordinary clicks and drags do not trigger")
        check(!dispatch(.otherMouseDown), "start long press")
        try await wait("protected hold timer") { input.starts == 1 }
        input.point.y += 40
        check(!dispatch(.otherMouseDragged), "claimed gesture keeps drag")
        check(!dispatch(.otherMouseUp), "claimed gesture keeps release")
        check(input.ends == 1, "one long press ends once")
        check(input.restored.count == 2, "long press never replays")
        check(!dispatch(.otherMouseDown), "next click works")
        check(dispatch(.otherMouseUp), "short release after hold")
        check(input.restored.count == 3, "short click after hold is preserved")
        monitor.stop()

        let remapped = MouseMonitor(readDown: { false }, readPoint: { input.point })
        remapped.duration = { .quick }
        remapped.didBegin = { input.starts += 1 }
        remapped.didEnd = { _ in input.ends += 1 }
        remapped.receive(mouseEvent(.otherMouseDown))
        try await wait("driver synthesized press") { input.starts == 2 }
        try await Task.sleep(for: .milliseconds(130))
        check(input.ends == 1, "missing hardware bit must not end a remapped hold")
        remapped.receive(mouseEvent(.otherMouseUp))
        check(input.ends == 2, "driver synthesized release")
        remapped.stop()

        let actual = MouseMonitor(readDown: { true })
        var upLocation: CGPoint?
        actual.duration = { .quick }
        actual.didBegin = { input.starts += 1 }
        actual.didEnd = { upLocation = $0 }
        actual.receive(mouseEvent(.otherMouseDown))
        try await wait("real up coordinates") { input.starts == 3 }
        actual.receive(mouseEvent(.otherMouseUp))
        if let primary = NSScreen.screens.first {
            let expected = CGPoint(x: 345, y: primary.frame.maxY - 552)
            check(upLocation == expected, "Quartz up converted to AppKit screen location")
        }
        actual.stop()
    }
}
