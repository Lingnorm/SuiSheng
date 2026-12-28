import AppKit
import WebKit

/// A custom composer with keyboard handling but no public text-field role.
private final class OpaqueComposer: NSTextView {
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
}

/// Target of the separate Accessibility test process. All text is local to
/// this disposable window. No browser, document, network or microphone.
@MainActor final class TextControls: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: .init(x: 32, y: 50, width: 370, height: 92),
                                  styleMask: [.titled], backing: .buffered, defer: false)
    private var view: NSView?
    private var web: WKWebView?
    private let paste = NSMenuItem(title: "粘贴", action: nil, keyEquivalent: "v")
    private let sample = "前🙂后"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        let app = NSMenuItem()
        app.submenu = NSMenu(title: "测试")
        bar.addItem(app)
        let edit = NSMenuItem()
        let submenu = NSMenu(title: "编辑")
        submenu.autoenablesItems = false
        submenu.addItem(paste)
        edit.submenu = submenu
        bar.addItem(edit)
        NSApp.mainMenu = bar
        window.title = "随声 · 写入测试"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { NSApp.terminate(nil) }
        Task {
            do {
                for try await command in FileHandle.standardInput.bytes.lines {
                    if command == "exit" { break }
                    let reply = try await handle(command)
                    print(reply)
                    fflush(__stdoutp)
                }
            } catch { print(error) }
            window.orderOut(nil)
            NSApp.terminate(nil)
        }
    }

    private func handle(_ command: String) async throws -> String {
        if command == "value" {
            if let web {
                return try await web.evaluateJavaScript("current.value || current.innerText") as? String ?? "nil"
            }
            return (window.firstResponder as? NSTextView)?.string ?? "nil"
        }
        if command == "move" {
            (window.firstResponder as? NSTextView)?.setSelectedRange(.init(location: 0, length: 0))
            return "ready"
        }
        if command == "disablePaste" {
            paste.isEnabled = false
            return "ready"
        }
        let rect = window.contentView!.bounds.insetBy(dx: 10, dy: 15)
        if command.hasPrefix("web") {
            if web == nil {
                view?.removeFromSuperview()
                let page = WKWebView(frame: rect)
                web = page
                window.contentView!.addSubview(page)
                page.loadHTMLString("""
                    <input id="webField" value="前🙂后"><textarea id="webArea">前🙂后</textarea>
                    <div id="webRich" contenteditable="true">前🙂后</div>
                    <input id="webPassword" type="password" value="abc">
                    <input id="webReadOnly" readonly value="前🙂后">
                    """, baseURL: nil)
                while page.isLoading { try await Task.sleep(for: .milliseconds(40)) }
                window.makeFirstResponder(page)
            }
            guard let web, ["webField", "webArea", "webRich", "webPassword", "webReadOnly"].contains(command)
            else { return "invalid" }
            _ = try await web.evaluateJavaScript("""
                var current = document.getElementById('\(command)');
                if (current.isContentEditable) { current.textContent = "前🙂后"; }
                else if (current.type !== "password") { current.value = "前🙂后"; }
                current.focus();
                if (current.setSelectionRange) { current.setSelectionRange(1,3); }
                else {
                    var r = document.createRange(); r.setStart(current.firstChild, 1); r.setEnd(current.firstChild, 3);
                    var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
                }
                true
                """)
        } else {
            web?.removeFromSuperview()
            web = nil
            view?.removeFromSuperview()
            switch command {
            case "composer":
                paste.isEnabled = true
                let control = OpaqueComposer(frame: rect)
                control.string = sample
                view = control
            case "button":
                let button = NSButton(title: "只读按钮", target: nil, action: nil)
                button.frame = rect
                view = button
            case "field", "search", "password":
                let control: NSTextField = command == "password" ? NSSecureTextField(frame: rect) :
                    (command == "search" ? NSSearchField(frame: rect) : NSTextField(frame: rect))
                control.stringValue = sample
                view = control
            case "area", "readonly", "caret", "emojiCaret", "start":
                let control = NSTextView(frame: rect)
                control.string = sample
                control.isEditable = command != "readonly"
                control.isSelectable = true
                view = control
            default: return "invalid"
            }
            window.contentView!.addSubview(view!)
            window.makeFirstResponder(view)
            if command != "button" {
                let location = command == "start" ? 0 : command == "emojiCaret" ? 3 : 1
                let length = ["caret", "emojiCaret", "start"].contains(command) ? 0 : 2
                (window.firstResponder as? NSTextView)?.setSelectedRange(.init(location: location, length: length))
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        return "ready"
    }
}

@main @MainActor struct Fixture {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = TextControls()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
