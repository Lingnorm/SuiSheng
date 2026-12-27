import AppKit
import ApplicationServices

/// Some WeChat 4 windows publish a standard Edit menu but no text control.
/// This secondary path only applies to that presentation. Any actual field
/// (including a read-only or secure one) must pass the normal field checks.
enum WeChatInput {
    /// A click while finalizing may have switched chats inside the same
    /// window. Compare only counters, without observing clicks or their locations.
    struct Handoff: Equatable, Sendable {
        private let left = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        private let right = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        var unchanged: Bool { self == Handoff() }
    }

    static func supports(_ bundleID: String?) -> Bool {
        bundleID == "com.tencent.xinWeChat" || bundleID == "com.tencent.xinWeChat.dual"
    }

    static func window(app: AXUIElement, focus: CFTypeRef?, result: AXError) -> AXUIElement? {
        if let focus {
            guard result == .success, CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
            let element = focus as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.15)
            guard let role = value(element, kAXRoleAttribute) as? String,
                  [kAXWindowRole, kAXApplicationRole, kAXGroupRole, kAXUnknownRole].contains(role),
                  value(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                  value(element, kAXEnabledAttribute) as? Bool != false,
                  value(element, "AXProtectedContent") as? Bool != true,
                  value(element, "AXReadOnly") as? Bool != true else { return nil }
        } else if ![.noValue, .attributeUnsupported, .notImplemented].contains(result) {
            return nil
        }

        guard let window = element(app, kAXFocusedWindowAttribute),
              value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(window, kAXMinimizedAttribute) as? Bool != true,
              value(window, kAXModalAttribute) as? Bool != true,
              !children(window).contains(where: { value($0, kAXRoleAttribute) as? String == kAXSheetRole }),
              hasEnabledPaste(app), let stillFocused = element(app, kAXFocusedWindowAttribute),
              CFEqual(window, stillFocused) else { return nil }
        return window
    }

    private static func hasEnabledPaste(_ app: AXUIElement) -> Bool {
        guard let bar = element(app, kAXMenuBarAttribute) else { return false }
        for entry in children(bar) {
            guard let title = value(entry, kAXTitleAttribute) as? String,
                  ["编辑", "編輯", "Edit"].contains(title),
                  let menu = children(entry).first else { continue }
            for item in children(menu) {
                let selector = value(item, kAXIdentifierAttribute) as? String
                let key = value(item, kAXMenuItemCmdCharAttribute) as? String
                guard selector == "paste:" ||
                        (key?.uppercased() == "V" && value(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0)
                else { continue }
                return value(item, kAXEnabledAttribute) as? Bool == true
            }
        }
        return false
    }

    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        guard !Task.isCancelled else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &raw) == .success else { return nil }
        return raw
    }

    private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        guard let raw = value(parent, key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let child = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.15)
        return child
    }

    private static func children(_ parent: AXUIElement) -> [AXUIElement] {
        guard let items = value(parent, kAXChildrenAttribute) as? [AnyObject] else { return [] }
        return items.prefix(40).compactMap { raw -> AXUIElement? in
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let child = raw as! AXUIElement
            AXUIElementSetMessagingTimeout(child, 0.15)
            return child
        }
    }
}
