import AppKit
import ApplicationServices

/// Observes only extra mouse buttons. No keys and no polling while idle.
/// The default path does not intercept or post any events.
@MainActor final class MouseMonitor {
    var duration: () -> HoldDuration = { .normal }
    var didBegin: () -> Void = {}
    var didMove: (CGPoint) -> Void = { _ in }
    var didEnd: (CGPoint) -> Void = { _ in }
    private var gesture = HoldGesture()
    private var local: Any?
    private var global: Any?
    private var deadline: Timer?
    private var releaseCheck: Timer?
    private let readDown: () -> Bool
    private let readPoint: () -> CGPoint
    private let useEventCoordinates: Bool

    // Used only by the optional, user-authorized conflict protection mode.
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var heldClick: CGEvent?
    private var claimed = false
    private var observedHardwareDown = false

    init(readDown: @escaping () -> Bool = {
             NSEvent.pressedMouseButtons & (1 << 2) != 0 ||
               CGEventSource.buttonState(.hidSystemState, button: .center)
         },
         readPoint: (() -> CGPoint)? = nil) {
        self.readDown = readDown
        self.readPoint = readPoint ?? { NSEvent.mouseLocation }
        useEventCoordinates = readPoint == nil
    }

    @discardableResult func start(protect: Bool = false) -> Bool {
        let canIntercept = protect && AXIsProcessTrusted()
        if canIntercept, let tap, CGEvent.tapIsEnabled(tap: tap) { return true }
        if !canIntercept, global != nil, local != nil { return false }
        stop()
        if canIntercept && installTap() { return true }
        let mask: NSEvent.EventTypeMask = [.otherMouseDown, .otherMouseDragged, .otherMouseUp]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.receive(event)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.receive(event)
            return event
        }
        return false
    }

    func stop() {
        reset()
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        runLoopSource = nil
        heldClick = nil
        claimed = false
    }

    func reset() {
        gesture.reset()
        invalidateTimers()
    }

    private func invalidateTimers() {
        deadline?.invalidate()
        deadline = nil
        releaseCheck?.invalidate()
        releaseCheck = nil
    }

    func receive(_ event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        switch event.type {
        case .otherMouseDown: handle(gesture.press(button: event.buttonNumber, at: readPoint()))
        case .otherMouseDragged:
            let point = readPoint()
            if gesture.state == .listening { didMove(point) }
            else { handle(gesture.move(to: point)) }
        case .otherMouseUp:
            handle(gesture.release(button: event.buttonNumber), releasePoint: pointAtRelease(event.cgEvent))
        default: break
        }
    }

    // Prefer the event's timestamped position to the possibly newer pointer
    // location. Quartz uses the top left of the primary display as its origin.
    private func pointAtRelease(_ event: CGEvent?) -> CGPoint {
        guard useEventCoordinates, let event, let primary = NSScreen.screens.first else { return readPoint() }
        let p = event.location
        return CGPoint(x: p.x, y: primary.frame.maxY - p.y)
    }

    private var physicalDown: Bool {
        if readDown() {
            observedHardwareDown = true
            return true
        }
        // Remapped mice and trackpad utilities may emit down/up without a
        // hardware bit. Trust those paired events unless a bit was observed.
        return !observedHardwareDown
    }

    private func handle(_ action: HoldGesture.Action, releasePoint: CGPoint? = nil) {
        switch action {
        case .none: break
        case .arm:
            invalidateTimers()
            observedHardwareDown = readDown()
            let timer = Timer(timeInterval: duration().seconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let action = self.gesture.threshold(at: self.readPoint(), stillDown: self.physicalDown)
                    self.handle(action)
                }
            }
            deadline = timer
            RunLoop.main.add(timer, forMode: .common)
        case .begin:
            if heldClick != nil { claimed = true }
            // The matching up event can go missing if the user switches desktops or apps.
            let timer = Timer(timeInterval: 0.065, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.physicalDown { self.didMove(self.readPoint()) }
                    else { self.handle(self.gesture.release(button: 2)) }
                }
            }
            releaseCheck = timer
            RunLoop.main.add(timer, forMode: .common)
            didBegin()
        case .finish:
            invalidateTimers()
            didEnd(releasePoint ?? readPoint())
        case .disarm:
            invalidateTimers()
        }
    }

    // A packet is borrowed only for the synchronous call on the main run loop.
    private struct Packet: @unchecked Sendable {
        let proxy: CGEventTapProxy
        let event: CGEvent
    }

    private func installTap() -> Bool {
        let mask = [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<MouseMonitor>.fromOpaque(context).takeUnretainedValue()
            let packet = Packet(proxy: proxy, event: event)
            let pass = MainActor.assumeIsolated {
                monitor.filter(type, event: packet.event) { original in
                    original.tapPostEvent(packet.proxy)
                }
            }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                            options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                            userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Return true to pass the current event on to its original destination.
    /// Replay only the user's original middle-down before its matching short up
    /// or drag. A completed long hold never leaks a click into the target app.
    func filter(_ type: CGEventType, event: CGEvent, replay: (CGEvent) -> Void) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if gesture.state == .listening { handle(gesture.release(button: 2)) }
            reset()
            heldClick = nil
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard event.getIntegerValueField(.mouseEventButtonNumber) == 2 else { return true }
        switch type {
        case .otherMouseDown:
            if gesture.state == .listening { handle(gesture.release(button: 2)) }
            reset()
            guard let copy = event.copy() else { return true }
            heldClick = copy
            claimed = false
            handle(gesture.press(button: 2, at: readPoint()))
            return false
        case .otherMouseDragged:
            guard let original = heldClick else { return true }
            let point = readPoint()
            if gesture.state == .listening {
                didMove(point)
                return false
            }
            let action = gesture.move(to: point)
            guard action == .disarm || (gesture.state == .idle && !claimed) else { return false }
            handle(action)
            heldClick = nil
            replay(original)
            return true
        case .otherMouseUp:
            guard let original = heldClick else { return true }
            let short = !claimed
            heldClick = nil
            handle(gesture.release(button: 2), releasePoint: pointAtRelease(event))
            if short { replay(original) }
            return short
        default:
            return true
        }
    }
}
