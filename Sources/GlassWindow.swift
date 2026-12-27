import AppKit

/// WindowServer can draw a dark outline with the window shadow on macOS.
/// It is absent from content-only captures. Glass also draws beyond its
/// curve, so clip the entire content layer as well as removing that shadow.
@MainActor enum GlassSurface {
    static let windowRadius: CGFloat = 26
    static let bubbleRadius: CGFloat = 24

    static func configure(_ window: NSWindow, radius: CGFloat) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        guard let view = window.contentView else { return }
        view.wantsLayer = true
        view.layer?.cornerCurve = .continuous
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
    }
}

/// The glass content supplies the entire silhouette. A transparent titled
/// window would add a second, differently rounded edge when it becomes key.
@MainActor final class GlassWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(title: String, content: NSView, showsTitle: Bool = true, miniaturizable: Bool = false) {
        let rect = NSRect(origin: .zero, size: content.fittingSize)
        super.init(contentRect: rect, styleMask: miniaturizable ? [.closable, .miniaturizable] : [.closable],
                   backing: .buffered, defer: false)
        self.title = title
        isMovableByWindowBackground = true
        let root = NSView(frame: rect)
        content.frame = root.bounds
        content.autoresizingMask = [.width, .height]
        root.addSubview(content)
        contentView = root
        GlassTitleBar.install(on: self, in: root, showsTitle: showsTitle)
        center()
    }

    // AppKit normally validates ⌘W against the built-in title bar.
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(performClose(_:)) { return attachedSheet == nil }
        return super.validateMenuItem(item)
    }

    override func performClose(_ sender: Any?) {
        if attachedSheet == nil { close() }
    }
}

/// Keep the standard AppKit controls and a draggable header without
/// overlapping the glass with a second material, mask or focus ring.
@MainActor final class GlassTitleBar: NSView {
    static func install(on window: NSWindow, in root: NSView, showsTitle: Bool = true) {
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        GlassSurface.configure(window, radius: GlassSurface.windowRadius)
        let height: CGFloat = 38
        let bar = GlassTitleBar(frame: NSRect(x: 0, y: root.bounds.height - height,
                                               width: root.bounds.width, height: height))
        bar.autoresizingMask = [.width, .minYMargin]
        root.addSubview(bar)
        if showsTitle {
            let label = NSTextField(labelWithString: window.title)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.sizeToFit()
            label.setFrameOrigin(.init(x: floor((bar.bounds.width - label.frame.width) / 2),
                                       y: floor((height - label.frame.height) / 2)))
            label.autoresizingMask = [.minXMargin, .maxXMargin]
            bar.addSubview(label)
        }

        let controls: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, type) in controls.enumerated() {
            guard let button = NSWindow.standardWindowButton(type, for: window.styleMask) else { continue }
            button.setFrameOrigin(.init(x: 13 + 23 * CGFloat(index), y: (height - button.frame.height) / 2))
            bar.addSubview(button)
            button.target = window
            switch type {
            case .closeButton:
                button.action = #selector(NSWindow.performClose(_:))
                window.setAccessibilityCloseButton(button)
            case .miniaturizeButton:
                button.action = #selector(NSWindow.miniaturize(_:))
                button.isEnabled = window.isMiniaturizable
                window.setAccessibilityMinimizeButton(button)
            default:
                button.isEnabled = false
                window.setAccessibilityZoomButton(button)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit is NSTextField ? self : hit
    }

    // Hand the press to WindowServer exactly once. performDrag returns
    // immediately, so a second move in mouseDragged can fight the native
    // drag using coordinates from an earlier window position.
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}
