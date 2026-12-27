import AppKit
import AVFoundation

@MainActor final class ApplicationController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = SettingsModel()
    private let mouse = MouseMonitor()
    private let dictation = Dictation(bubble: BubbleController())
    private var settings: SettingsWindow?
    private var about: AboutWindow?
    private var item: NSStatusItem!
    private var exampleTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu

        model.onChange = { [weak self] in self?.updateIcon() }
        model.done = { [weak self] in self?.settings?.close() }
        model.preview = { [weak self] in self?.preview() }
        model.resume = { [weak self] in self?.togglePause() }
        model.configureMouse = { [weak self] protect in self?.mouse.start(protect: protect) ?? false }
        mouse.duration = { [weak self] in self?.model.hold ?? .normal }
        mouse.didBegin = { [weak self] in self?.start(.middle) }
        mouse.didMove = { [weak self] point in self?.dictation.drag(to: point) }
        mouse.didEnd = { [weak self] point in self?.dictation.release(at: point) }
        dictation.onStatusChange = { [weak self] status in
            self?.model.busy = status != .idle
            if status == .idle || status == .editing { self?.mouse.reset() }
            self?.updateIcon()
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspendCapture), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(suspendCapture),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)

        configureApplicationMenu()
        model.refresh()
        model.prepare()
        model.reconnectMouse()
        if model.microphone != .authorized || !UserDefaults.standard.bool(forKey: "seenSettings") {
            showSettings()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refresh()
        if model.protectionRequested { model.reconnectMouse() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        exampleTask?.cancel()
        mouse.stop()
        dictation.cancel(silent: true)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func configureApplicationMenu() {
        let main = NSMenu()
        let application = NSMenu()
        application.addItem(withTitle: "关于我", action: #selector(showAbout), keyEquivalent: "").target = self
        application.addItem(.separator())
        application.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        application.addItem(withTitle: "退出随声", action: #selector(quit), keyEquivalent: "q").target = self
        let top = NSMenuItem()
        top.submenu = application
        main.addItem(top)
        let windows = NSMenu()
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let section = NSMenuItem()
        section.submenu = windows
        main.addItem(section)
        NSApp.mainMenu = main
    }

    private var statusText: String {
        if model.paused { return "已暂停" }
        switch dictation.status {
        case .listening: return "正在听写"
        case .finishing: return "正在识别"
        case .editing: return "正在编辑"
        case .idle: break
        }
        if model.microphone != .authorized { return "需要麦克风权限" }
        switch model.preparation {
        case .checking: return "正在准备"
        case .failed: return "语言包不可用"
        case .installing: return "正在下载语言包"
        case .ready: return "长按中键听写"
        }
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let symbol: String
        switch dictation.status {
        case .listening: symbol = "stop.circle.fill"
        case .finishing: symbol = "ellipsis.circle"
        case .editing: symbol = "pencil.circle"
        case .idle: symbol = model.paused ? "pause.circle" : "waveform"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "随声")
        image?.isTemplate = true
        button.image = image
        button.title = image == nil ? "随声" : ""
        button.toolTip = "随声 · " + statusText
        button.setAccessibilityLabel("随声，" + statusText)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ action: Selector, _ key: String = "") {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: key)
            row.target = self
            row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(row)
        }
        let heading = NSMenuItem(title: "随声 · " + statusText, action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        switch dictation.status {
        case .idle:
            if dictation.canRecover {
                add("找回上次未确认的文字…", "doc.text", #selector(recoverDraft))
            }
            if !model.paused, model.isReady {
                add("开始听写", "mic", #selector(startFromMenu))
            }
            add(model.paused ? "恢复中键听写" : "暂停中键听写",
                model.paused ? "play.circle" : "pause.circle", #selector(togglePause))
        case .listening:
            add(dictation.continuingDraft ? "插入草稿" : "结束并复制", "stop.circle", #selector(finishFromMenu))
            add(dictation.continuingDraft ? "插入并选中本段" : "编辑后复制…", "pencil", #selector(editFromMenu))
            add("取消本次听写", "xmark.circle", #selector(cancelFromMenu))
        case .editing:
            add("显示编辑窗口", "pencil", #selector(showEditor))
            add("放弃编辑", "xmark.circle", #selector(cancelFromMenu))
        case .finishing:
            add("取消本次听写", "xmark.circle", #selector(cancelFromMenu))
        }
        menu.addItem(.separator())
        add("设置…", "gearshape", #selector(showSettings), ",")
        add("关于我", "person.crop.circle", #selector(showAbout))
        add("退出随声", "power", #selector(quit), "q")
    }

    @objc private func showAbout() {
        if about == nil { about = AboutWindow() }
        about?.show()
    }

    @objc private func showSettings() {
        model.refresh()
        if settings == nil { settings = SettingsWindow(model: model) }
        settings?.show()
        UserDefaults.standard.set(true, forKey: "seenSettings")
    }

    @objc private func togglePause() {
        model.paused.toggle()
        if model.paused {
            mouse.stop()
            suspendCapture()
        } else {
            model.reconnectMouse()
        }
        updateIcon()
    }

    @objc private func startFromMenu() { start(.menu) }
    @objc private func finishFromMenu() { dictation.finish() }
    @objc private func editFromMenu() { dictation.finish(.edit) }
    @objc private func recoverDraft() {
        exampleTask?.cancel()
        dictation.recoverDraft()
    }
    @objc private func showEditor() { dictation.editor?.bringForward() }
    @objc private func cancelFromMenu() { mouse.reset(); dictation.cancel() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func suspendCapture() {
        mouse.reset()
        exampleTask?.cancel()
        dictation.cancel(silent: true)
    }

    private func start(_ trigger: CaptureTrigger) {
        guard !model.paused, dictation.status == .idle || dictation.status == .editing else { mouse.reset(); return }
        exampleTask?.cancel()
        let point = NSEvent.mouseLocation
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            mouse.reset()
            dictation.bubble.hide()
            showSettings()
            return
        }
        guard let engine = model.engine else {
            mouse.reset()
            dictation.bubble.begin(at: point)
            dictation.bubble.show(.init(phase: .info, title: statusText, text: "准备好后请重新长按中键"),
                                   dismissAfter: 2)
            if case .failed = model.preparation { showSettings() }
            return
        }
        dictation.begin(engine: engine, trigger: trigger, at: point)
        if dictation.status == .editing { mouse.reset(); showEditor() }
    }

    private func preview() {
        guard dictation.status == .idle else { return }
        exampleTask?.cancel()
        let bubble = dictation.bubble
        bubble.begin(at: NSEvent.mouseLocation)
        exampleTask = Task {
            let line = "明天一起去吃鸡蛋灌饼"
            let levels = [0.21, 0.56, 0.33, 0.88, 0.54, 0.16, 0.39]
            for i in 1...line.count {
                guard !Task.isCancelled else { return }
                let count = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? line.count : i
                if count == i { bubble.meter(levels[i % levels.count]) }
                bubble.showExample(String(line.prefix(count)))
                if count == line.count { return }
                do { try await Task.sleep(for: .milliseconds(74)) } catch { return }
            }
        }
    }
}

#if !TESTING
@main struct SuiShengApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ApplicationController()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
