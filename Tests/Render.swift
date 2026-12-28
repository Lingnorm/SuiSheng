import AppKit
import SwiftUI

@MainActor enum Render {
    static func save(_ view: NSView, _ file: URL) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rect = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { fatalError("image") }
        view.cacheDisplay(in: rect, to: rep)
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: file)
        print(file.lastPathComponent, view.bounds.size)
    }

    static func previews(in directory: URL) async throws {
        // Offscreen cacheDisplay has no window-server backdrop. Exercise
        // the same opaque variant used with Reduce Transparency instead.
        FloatingGlass.opaquePreview = true
        defer { FloatingGlass.opaquePreview = false }
        let suite = "local.suisheng.render-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SettingsModel(defaults: defaults)
        model.usePreviewState(.notDetermined, stage: .ready)
        let window = SettingsWindow(model: model).testWindow
        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(200))
        try save(window.contentView!, directory.appendingPathComponent("settings.png"))
        model.usePreviewState(.authorized, stage: .ready, accessibility: true)
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(150))
        try save(window.contentView!, directory.appendingPathComponent("ready-dark.png"))
        window.appearance = NSAppearance(named: .aqua)
        model.usePreviewState(.denied, stage: .failed("语言包准备失败，请检查网络后重试"))
        try await Task.sleep(for: .milliseconds(150))
        try save(window.contentView!, directory.appendingPathComponent("error.png"))
        let panel = BubbleController()
        panel.begin(at: CGPoint(x: 400, y: 320))
        for level in [0.28, 0.63, 0.39, 0.95, 0.71, 0.43, 0.22] { panel.meter(level) }
        let states = [
            BubbleState(phase: .recording, title: "正在听写", text: "请把明天下午的会议改到星期五", hint: "松开复制 · 拖动选择", trigger: .middle, writeAccess: .available),
            BubbleState(phase: .copied, title: "已复制到剪贴板", text: "请把明天下午的会议改到星期五。", hint: "⌘ V 粘贴"),
            BubbleState(phase: .recording, title: "正在听写", text: String(repeating: "开始说一段很长的话，今天的天气非常好。", count: 16) + "这是最后一句话。", hint: "松开复制 · 拖动选择", trigger: .middle)
        ]
        for (index, state) in states.enumerated() {
            panel.show(state)
            try await Task.sleep(for: .milliseconds(120))
            try save(panel.testPanel.contentView!, directory.appendingPathComponent("bubble-\(index).png"))
        }
        panel.hover(at: panel.targets!.cancel.center)
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("cancel.png"))
        panel.show(.init(phase: .recording, title: "正在听写", text: "等写入亮起后松开",
                         hint: "正在获取输入框…", trigger: .middle, writeAccess: .preparing))
        panel.hover(at: panel.targets!.write.center)
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("waiting.png"))
        panel.show(states[0])
        panel.hover(at: panel.targets!.write.center)
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("write.png"))
        panel.hover(at: panel.targets!.button(for: .question).center)
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("mark.png"))
        try save(panel.testPalette.contentView!, directory.appendingPathComponent("palette.png"))
        for (key, appearance, file) in [(PaletteKey.space, NSAppearance.Name.aqua, "space.png"),
                                        (.deleteBackward, .darkAqua, "delete-dark.png")] {
            panel.testEditPalette.appearance = NSAppearance(named: appearance)
            panel.hover(at: panel.targets!.button(for: key).center)
            try await Task.sleep(for: .milliseconds(100))
            try save(panel.testEditPalette.contentView!, directory.appendingPathComponent(file))
        }
        panel.show(.init(phase: .writeReview, title: "请核对输入框", text: "请把明天下午的会议改到星期五。"))
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("recovery.png"))
        panel.show(.init(phase: .weChatReview, title: "请核对微信输入框", text: "请把明天下午的会议改到星期五。"))
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("wechat.png"))
        panel.begin(at: CGPoint(x: 300, y: NSScreen.main!.visibleFrame.maxY - 8))
        panel.show(states[0])
        panel.hover(at: panel.targets!.edit.center)
        try await Task.sleep(for: .milliseconds(80))
        try save(panel.testPanel.contentView!, directory.appendingPathComponent("edit.png"))
        panel.hide()
        let editor = TranscriptEditor()
        // cacheDisplay omits glass button faces and can draw their labels
        // black on dark backgrounds. Use opaque buttons for layout previews.
        for case let button as NSButton in editor.testContent.subviews { button.bezelStyle = .push }
        editor.present("请帮我把明天下午的会议改到星期五。", at: CGPoint(x: 540, y: 355))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            editor.testWindow.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(100))
            let file = appearance == .aqua ? "editor.png" : "editor-dark.png"
            try save(editor.testWindow.contentView!, directory.appendingPathComponent(file))
        }
        editor.dismiss()
        let about = AboutWindow(pictureURL: URL(fileURLWithPath: "Resources/Appreciation.jpg")).testWindow
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            about.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(100))
            let file = appearance == .aqua ? "about.png" : "about-dark.png"
            try save(about.contentView!, directory.appendingPathComponent(file))
        }
    }
}
