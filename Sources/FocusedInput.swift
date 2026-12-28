import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum WriteOutcome: Sendable, Equatable {
    case confirmed, requestedInWeChat, unconfirmed, sentUnverified
}

/// Capture the original destination before either the recognizer or editor
/// finishes. Validation and insertion always refer to that same snapshot.
struct WriteDestination: Sendable {
    let isWeChat: Bool
    let isCurrent: @Sendable () async -> Bool
    let insert: @Sendable (String) async -> WriteOutcome
    // Only for the button state while our editor temporarily owns keyboard
    // focus. Never used to authorize an insertion.
    var checkWhileEditing: (@Sendable () async -> Bool)?
    var deletionTarget: DeletionTarget = .unavailable
    var deleteBackward: @Sendable () async -> DeletionOutcome = { .unavailable }
}

enum InputFocus: Sendable {
    case needsPermission, preparing, noTarget
    case editable(WriteDestination)

    var destination: WriteDestination? {
        if case .editable(let destination) = self { return destination }
        return nil
    }

    var access: WriteAccess {
        switch self {
        case .needsPermission: .needsPermission
        case .preparing: .preparing
        case .noTarget: .noTarget
        case .editable: .available
        }
    }
}

typealias FocusProbe = @Sendable () async -> InputFocus

/// Accessibility calls can block on another app's main thread. Keep them off
/// our UI actor. Keep only identity and selection metadata, never input text.
actor FocusedInput {
    private let frontmost: @Sendable () -> pid_t?
    private let trusted: @Sendable () -> Bool
    private let isWeChat: @Sendable (pid_t) -> Bool
    private var lastRequest: (pid: pid_t, time: ContinuousClock.Instant, accepted: Bool)?
    private var lastSpace: (pid: pid_t, time: ContinuousClock.Instant)?

    init(frontmost: @escaping @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         trusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
         isWeChat: @escaping @Sendable (pid_t) -> Bool = {
             WeChatInput.supports(NSRunningApplication(processIdentifier: $0)?.bundleIdentifier)
         }) {
        self.frontmost = frontmost
        self.trusted = trusted
        self.isWeChat = isWeChat
    }

    // The handle is opaque outside this actor. It is carried by a closure
    // between samples and only accessed here, on the same serial executor.
    private struct Target: @unchecked Sendable {
        let pid: pid_t
        let element: AXUIElement
        let range: NSRange?
        let useUnicode: Bool
        let chromiumLength: Int?
        var isWeChat: Bool { range == nil }

        func matches(_ other: Target) -> Bool {
            pid == other.pid && CFEqual(element, other.element) && useUnicode == other.useUnicode && isWeChat == other.isWeChat
        }
    }

    func probe() async -> InputFocus {
        guard trusted() else { return .needsPermission }
        guard !Task.isCancelled, let pid = frontmost() else { return .noTarget }
        var hidden = false
        var preparing = false
        var target = focused(in: pid) { app in
            guard !Task.isCancelled, trusted(), !IsSecureEventInputEnabled(), frontmost() == pid else { return }
            hidden = true
            preparing = requestAccessibility(in: app, pid: pid)
        }
        // The renderer publishes the caret asynchronously. Only retry a
        // missing tree, never a rejected field. Don't follow an app switch
        // during this sample or repeat the activation request.
        for delay in [30, 65] {
            guard hidden else { break }
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return .noTarget }
            guard !Task.isCancelled, trusted() else { return .noTarget }
            hidden = false
            target = focused(in: pid) { _ in hidden = true }
        }
        guard let target else { return hidden && preparing ? .preparing : .noTarget }
        // A live caret proves this app's accessibility tree is ready. Keep
        // the cooldown current so moving onto a disabled control during a
        // long session cannot start another activation request.
        if lastRequest?.pid == target.pid { lastRequest = (target.pid, .now, false) }
        return .editable(WriteDestination(isWeChat: target.isWeChat,
            isCurrent: { [self] in await isCurrent(target) },
            insert: { [self] text in await insert(text, into: target) },
            checkWhileEditing: { [self] in await isCurrent(target, editorHasFocus: true) },
            deletionTarget: DeletionTarget(range: target.range),
            deleteBackward: { [self] in await deleteBackward(in: target) }))
    }

    private func isCurrent(_ target: Target, editorHasFocus: Bool = false) -> Bool {
        guard !Task.isCancelled, trusted(),
              let current = focused(in: target.pid, retaining: editorHasFocus ? target : nil),
              target.matches(current), target.range == current.range,
              target.chromiumLength == current.chromiumLength else { return false }
        return !Task.isCancelled
    }

    // Electron may initially expose only a window. Opt in through the
    // application's advertised capability, never a list of product names.
    // Electron 43 debounces the request for ~2 s. Reissuing it on each
    // sample can keep the accessibility tree from ever becoming available.
    private func requestAccessibility(in app: AXUIElement, pid: pid_t) -> Bool {
        let now = ContinuousClock.now
        if let lastRequest, lastRequest.pid == pid,
           lastRequest.time.duration(to: now) < .seconds(15) {
            return lastRequest.accepted && lastRequest.time.duration(to: now) < .seconds(3)
        }
        let key = "AXManualAccessibility" as CFString
        var current: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, key, &current) == .success,
              let enabled = current as? Bool else {
            // Chromium without Electron may expose no focused node until
            // an accessibility client queries the application's role.
            // Keep this read separate: doing it before Electron's opt-in
            // can prevent older renderers from publishing a full tree.
            var role: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
            return false
        }
        var writable = DarwinBoolean(false)
        let accepted = !enabled &&
            AXUIElementIsAttributeSettable(app, key, &writable) == .success && writable.boolValue &&
            !Task.isCancelled && trusted() && !IsSecureEventInputEnabled() && frontmost() == pid &&
            AXUIElementSetAttributeValue(app, key, kCFBooleanTrue) == .success
        lastRequest = (pid, now, accepted)
        return accepted
    }

    // Activation is only allowed when looking for a new destination during
    // a recording. A recheck must never activate or bind another field.
    private func focused(in pid: pid_t, retaining original: Target? = nil,
                         ifHidden: (AXUIElement) -> Void = { _ in }) -> Target? {
        guard !IsSecureEventInputEnabled(), pid > 0, pid != getpid(), frontmost() == pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.20)
        var object: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object)
        if isWeChat(pid), let window = WeChatInput.window(app: app, focus: object, result: result) {
            guard pid == frontmost() else { return nil }
            return Target(pid: pid, element: window, range: nil, useUnicode: true, chromiumLength: nil)
        }
        let element: AXUIElement
        if result == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() {
            element = object as! AXUIElement
        } else if result == .noValue || result == .attributeUnsupported || (result == .success && object == nil) {
            // While a nonactivating panel is key, Electron can return no
            // AXFocusedUIElement even though the original node still reports
            // AXFocused and its live selection. Only check that saved node,
            // within the same window, and apply every normal field check.
            guard let original, original.pid == pid, original.chromiumLength != nil,
                  Self.inFocusedWindow(original.element, app: app) else {
                ifHidden(app)
                return nil
            }
            element = original.element
        } else {
            return nil
        }
        AXUIElementSetMessagingTimeout(element, 0.20)

        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
                    kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute, kAXIsEditableAttribute,
                    "AXEditable", "AXReadOnly", "AXProtectedContent", "AXTextInputMarkedRange",
                    kAXNumberOfCharactersAttribute]
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == keys.count else { return nil }
        let info = Dictionary(uniqueKeysWithValues: zip(keys, values))
        guard let role = info[kAXRoleAttribute] as? String else { return nil }
        if [kAXWindowRole, kAXApplicationRole, kAXGroupRole, kAXUnknownRole, kAXScrollAreaRole, "AXWebArea"].contains(role) {
            ifHidden(app)
            return nil
        }
        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              info[kAXSubroleAttribute] as? String != kAXSecureTextFieldSubrole,
              info[kAXEnabledAttribute] as? Bool != false,
              info[kAXFocusedAttribute] as? Bool == true,
              info[kAXIsEditableAttribute] as? Bool != false,
              info["AXEditable"] as? Bool != false,
              info["AXReadOnly"] as? Bool != true,
              info["AXProtectedContent"] as? Bool != true,
              (info[kAXSelectedTextRangesAttribute] as? [Any])?.count ?? 1 <= 1,
              (Self.range(info["AXTextInputMarkedRange"])?.length ?? 0) == 0,
              let range = Self.range(info[kAXSelectedTextRangeAttribute]) else { return nil }

        // WebKit can report a writable AXSelectedText even on a read-only
        // input. AXValue's writability distinguishes these without reading it.
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success,
              let attributes = names as? [String] else { return nil }
        let chromium = attributes.contains("ChromeAXNodeId")
        if chromium {
            // An ARIA role alone can mimic an editable input with a fake
            // zero range. Chromium also publishes the live selection array
            // for a real caret, including in an empty contenteditable.
            guard let ranges = info[kAXSelectedTextRangesAttribute] as? [AnyObject],
                  ranges.count == 1, Self.range(ranges.first) == range else { return nil }
        }
        let web = chromium || attributes.contains("AXDOMIdentifier") || attributes.contains("AXDOMClassList")
        let canReplace = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString,
                                                       &writable) == .success && writable.boolValue
        guard pid == frontmost() else { return nil }
        return Target(pid: pid, element: element, range: range, useUnicode: web || !canReplace,
                      chromiumLength: chromium ? info[kAXNumberOfCharactersAttribute] as? Int : nil)
    }

    private static func inFocusedWindow(_ element: AXUIElement, app: AXUIElement) -> Bool {
        var owner: CFTypeRef?, active: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &owner) == .success,
              AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &active) == .success,
              let owner, let active, CFGetTypeID(owner) == AXUIElementGetTypeID() else { return false }
        return CFEqual(owner, active)
    }

    private static func range(_ object: AnyObject?) -> NSRange? {
        guard let object, CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        let value = object as! AXValue
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0,
              range.length <= Int.max - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func deleteBackward(in current: Target) async -> DeletionOutcome {
        // Never send a blind Backspace to an opaque window. Let the target
        // editor handle its own selection and composed characters.
        guard let range = current.range, isCurrent(current) else { return .unavailable }
        guard range.length > 0 || range.location > 0 else { return .atStart }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: false),
              !Task.isCancelled, trusted(), !IsSecureEventInputEnabled(), frontmost() == current.pid
        else { return .unavailable }
        down.flags = []
        up.flags = []
        down.postToPid(current.pid)
        up.postToPid(current.pid)
        let confirmed = await observe(current) { after in
            guard let caret = after.range, caret.length == 0 else { return false }
            if let old = current.chromiumLength, let new = after.chromiumLength {
                guard new < old else { return false }
                // CodeMirror may keep the same offset when the first letter
                // disappears. Require a one-unit shrink on the same node.
                if range.length == 0, caret == range, old - new == 1 { return true }
            }
            return range.length > 0 ? caret.location == range.location : caret.location < range.location
        }
        return confirmed ? .deleted : .unverified
    }

    private func insert(_ text: String, into current: Target) async -> WriteOutcome {
        // macOS can turn two rapid space events into a period, even across
        // different fields in the same app. Revalidate after any delay.
        if current.useUnicode, text == " ", let lastSpace, lastSpace.pid == current.pid {
            let deadline = lastSpace.time.advanced(by: .milliseconds(650))
            if .now < deadline {
                let handoff = current.isWeChat ? WeChatInput.Handoff() : nil
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return .unconfirmed }
                guard handoff?.unchanged != false else { return .unconfirmed }
            }
        }
        guard !text.isEmpty, isCurrent(current) else { return .unconfirmed }
        if current.useUnicode {
            // Some web controls acknowledge AXSelectedText but ignore the
            // replacement. Send one literal Unicode string to this PID only.
            let code = text == " " ? CGKeyCode(kVK_Space) : 0
            guard let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return .unconfirmed }
            let units = Array(text.utf16)
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            guard !Task.isCancelled, !IsSecureEventInputEnabled(), current.pid == frontmost() else { return .unconfirmed }
            down.postToPid(current.pid)
            up.postToPid(current.pid)
            lastSpace = text == " " ? (current.pid, .now) : nil
            if current.isWeChat { return .requestedInWeChat }
        } else {
            let response = AXUIElementSetAttributeValue(current.element, kAXSelectedTextAttribute as CFString,
                                                        text as CFString)
            guard response == .success else { return response == .cannotComplete ? .sentUnverified : .unconfirmed }
        }
        // Verify the result without reading the document. Never replay an
        // ambiguous write, which could insert the same sentence twice.
        guard let range = current.range else { return .sentUnverified }
        let count = text.utf16.count
        let end = range.location.addingReportingOverflow(count)
        guard !end.overflow else { return .sentUnverified }
        let breaks = current.chromiumLength == nil ? 0 : text.utf16.count(where: { $0 == 10 })
        let confirmed = await observe(current) { after in
            if after.range == NSRange(location: end.partialValue, length: 0) { return true }
            // Chromium contenteditable can count block breaks in the total
            // length but omit them from the caret offset. Require both
            // measurements to agree before accepting that alternate offset.
            if breaks > 0, breaks < count,
               after.range == NSRange(location: end.partialValue - breaks, length: 0),
               let oldLength = current.chromiumLength, let newLength = after.chromiumLength,
               oldLength >= range.length, newLength >= count,
               newLength - count == oldLength - range.length { return true }
            return false
        }
        return confirmed ? .confirmed : .sentUnverified
    }

    // A web composer may briefly hide its selection or update it in the
    // next render. Retry only the observation, never the input event.
    private func observe(_ current: Target, matches: (Target) -> Bool) async -> Bool {
        for delay in [0, 30, 65, 120, 160, 220] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, trusted(), !IsSecureEventInputEnabled(), frontmost() == current.pid
            else { return false }
            guard let after = focused(in: current.pid) else { continue }
            guard current.matches(after) else { return false }
            if matches(after) { return true }
        }
        return false
    }
}
