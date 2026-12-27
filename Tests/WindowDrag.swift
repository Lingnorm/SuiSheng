import AppKit

extension Suite {
    // No input is posted to the system. Stand in for WindowServer and
    // deliver delayed local events after the native drag has moved the frame.
    private final class DragWindow: NSWindow {
        var presses: [NSEvent] = []
        override func performDrag(with event: NSEvent) { presses.append(event) }
    }

    static func windowDragging() {
        let rect = NSRect(x: 300, y: 280, width: 452, height: 260)
        let win = DragWindow(contentRect: rect, styleMask: [.closable], backing: .buffered, defer: false)
        win.title = "拖动测试"
        win.isMovableByWindowBackground = true
        let root = NSView(frame: .init(origin: .zero, size: rect.size))
        win.contentView = root
        GlassTitleBar.install(on: win, in: root)
        let center = CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 19)
        guard let bar = root.hitTest(center) as? GlassTitleBar else { fatalError("title must be draggable") }
        check(!bar.mouseDownCanMoveWindow, "no second automatic background drag on the title")
        check(root.hitTest(.init(x: 100, y: center.y)) === bar, "empty header is draggable")
        check(root.hitTest(.init(x: 20, y: center.y)) is NSButton, "title drag does not intercept close")

        func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .init(x: x, y: center.y), modifierFlags: [],
                               timestamp: 1, windowNumber: win.windowNumber, context: nil, eventNumber: 1,
                               clickCount: 1, pressure: 1)!
        }
        let down = event(.leftMouseDown, x: center.x)
        bar.mouseDown(with: down)
        check(win.presses.count == 1 && win.presses.first === down, "one native drag for a single mouse press")
        var stable = true
        for index in 0..<240 {
            let step = index % 60
            let x = CGFloat(step < 30 ? step : 60 - step)
            let queued = event(.leftMouseDragged, x: center.x + (step < 30 ? 7 : -7))
            win.setFrameOrigin(.init(x: rect.minX + 5 * x, y: rect.minY + 2 * x))
            let nativeFrame = win.frame
            bar.mouseDragged(with: queued)
            if win.frame != nativeFrame { stable = false }
        }
        bar.mouseUp(with: event(.leftMouseUp, x: center.x))
        check(stable && win.presses.count == 1, "no competing move during rapid drags and reversals")
    }
}
