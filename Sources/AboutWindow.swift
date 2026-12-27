import AppKit
import SwiftUI

struct AboutView: View {
    static let firstLine = "我们的工作将写在Mac的历史上，"
    static let secondLine = "但是我现在急需 ¥6吃一张鸡蛋灌饼。"
    static let slogan = firstLine + secondLine
    static let codeLabel = "Nothing 的赞赏码"
    let picture: NSImage?
    @Environment(\.colorScheme) private var scheme

    private var request: AttributedString {
        var string = AttributedString(Self.secondLine)
        if let amount = string.range(of: "¥6") {
            string[amount].foregroundColor = scheme == .dark ? Color.seafoam : Color.jade
            string[amount].font = .system(size: 20, weight: .bold, design: .rounded)
        }
        return string
    }

    var body: some View {
        VStack(spacing: 19) {
            VStack(spacing: 5) {
                Text(verbatim: Self.firstLine)
                Text(request)
            }
            .font(.system(size: 18, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.slogan)

            if let picture {
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 384, height: 384)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel(Self.codeLabel)
            } else {
                Text("赞赏码图片未能加载").frame(width: 384, height: 120)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 47)
        .padding(.bottom, 18)
        .floatingGlass(radius: 26)
    }
}

@MainActor final class AboutWindow {
    private let window: NSWindow

    init(pictureURL: URL? = Bundle.main.url(forResource: "Appreciation", withExtension: "jpg")) {
        let host = NSHostingView(rootView: AboutView(picture: pictureURL.flatMap(NSImage.init(contentsOf:))))
        host.safeAreaRegions = []
        window = NSWindow(contentRect: .init(origin: .zero, size: host.fittingSize),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "关于我"
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.contentView = host
        window.center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    #if TESTING
    var testWindow: NSWindow { window }
    #endif
}
