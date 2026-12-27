import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum WriteOutcome: Sendable, Equatable {
    case confirmed, requestedInWeChat, unconfirmed
}

/// Capture the original destination before either the recognizer or editor
/// finishes. Validation and insertion always refer to that same snapshot.
struct WriteDestination: Sendable {
    let isWeChat: Bool
    let isCurrent: @Sendable () async -> Bool
    let insert: @Sendable (String) async -> WriteOutcome
}

enum InputFocus: Sendable {
    case needsPermission, noTarget
    case editable(WriteDestination)

    var destination: WriteDestination? {
        if case .editable(let destination) = self { return destination }
        return nil
    }

    var access: WriteAccess {
        switch self {
        case .needsPermission: .needsPermission
        case .noTarget: .noTarget
        case .editable: .available
        }
    }
}

typealias FocusProbe = @Sendable () async -> InputFocus

/// Accessibility calls can block on another app's main thread. Keep them off
/// our UI actor, and keep only the element identity and caret, never its text.
actor FocusedInput {
    private let frontmost: @Sendable () -> pid_t?
    private let trusted: @Sendable () -> Bool
    private let isWeChat: @Sendable (pid_t) -> Bool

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
        var isWeChat: Bool { range == nil }

        func matches(_ other: Target) -> Bool {
            pid == other.pid && CFEqual(element, other.element) && useUnicode == other.useUnicode && isWeChat == other.isWeChat
        }
    }

    func probe() async -> InputFocus {
        guard trusted() else { return .needsPermission }
        guard !Task.isCancelled, let target = focused() else { return .noTarget }
        return .editable(WriteDestination(isWeChat: target.isWeChat,
            isCurrent: { [self] in await isCurrent(target) },
            insert: { [self] text in await insert(text, into: target) }))
    }

    private func isCurrent(_ target: Target) -> Bool {
        guard !Task.isCancelled, trusted(), frontmost() == target.pid,
              let current = focused(), target.matches(current), target.range == current.range else { return false }
        return !Task.isCancelled
    }

    private func focused() -> Target? {
        guard !IsSecureEventInputEnabled(), let pid = frontmost(), pid > 0, pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.20)
        var object: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object)
        if isWeChat(pid), let window = WeChatInput.window(app: app, focus: object, result: result) {
            guard pid == frontmost() else { return nil }
            return Target(pid: pid, element: window, range: nil, useUnicode: true)
        }
        guard result == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let element = object as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.20)

        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
                    kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute, kAXIsEditableAttribute,
                    "AXEditable", "AXReadOnly", "AXProtectedContent", "AXTextInputMarkedRange"]
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == keys.count else { return nil }
        let info = Dictionary(uniqueKeysWithValues: zip(keys, values))
        guard let role = info[kAXRoleAttribute] as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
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
        let web = attributes.contains("AXDOMIdentifier") || attributes.contains("AXDOMClassList")
        let canReplace = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString,
                                                       &writable) == .success && writable.boolValue
        guard pid == frontmost() else { return nil }
        return Target(pid: pid, element: element, range: range, useUnicode: web || !canReplace)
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

    private func insert(_ text: String, into current: Target) async -> WriteOutcome {
        guard !text.isEmpty, isCurrent(current) else { return .unconfirmed }
        if current.useUnicode {
            // Some web controls acknowledge AXSelectedText but ignore the
            // replacement. Send one literal Unicode string to this PID only.
            guard let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return .unconfirmed }
            let units = Array(text.utf16)
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            guard !Task.isCancelled, !IsSecureEventInputEnabled(), current.pid == frontmost() else { return .unconfirmed }
            down.postToPid(current.pid)
            up.postToPid(current.pid)
            if current.isWeChat { return .requestedInWeChat }
        } else {
            guard AXUIElementSetAttributeValue(current.element, kAXSelectedTextAttribute as CFString,
                                               text as CFString) == .success else { return .unconfirmed }
        }
        // Verify the result without reading the document. Never replay an
        // ambiguous write, which could insert the same sentence twice.
        guard let range = current.range else { return .unconfirmed }
        let end = range.location.addingReportingOverflow(text.utf16.count)
        guard !end.overflow else { return .unconfirmed }
        for delay in [0, 30, 65, 120] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, trusted(), frontmost() == current.pid, let after = focused(),
                  current.matches(after) else { return .unconfirmed }
            if after.range == NSRange(location: end.partialValue, length: 0) { return .confirmed }
        }
        return .unconfirmed
    }
}
