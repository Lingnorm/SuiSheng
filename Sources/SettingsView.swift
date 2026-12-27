import AppKit
import SwiftUI

private struct SettingLine<Content: View>: View {
    let icon: String
    let name: String
    var note: String? = nil
    var emphasized = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24, height: 24)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 14, weight: .medium))
                if let note {
                    Text(note).font(.system(size: 12))
                        .foregroundStyle(emphasized ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 3)
            content().fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: note == nil ? 48 : 59)
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { scheme == .dark ? .seafoam : .jade }

    private var micNote: String {
        switch model.microphone {
        case .authorized: "仅在听写时开启"
        case .notDetermined: "首次使用需要麦克风权限"
        case .denied: "请在系统设置中允许随声使用麦克风"
        case .restricted: "设备已限制麦克风访问"
        @unknown default: "请检查麦克风权限"
        }
    }

    private var languageNote: String {
        switch model.preparation {
        case .checking: "正在检查本机语言包…"
        case .installing(let progress):
            progress > 0 ? "正在下载语言包 \(Int(progress * 100))%" : "正在下载语言包…"
        case .ready: "在本机识别，不保存录音"
        case .failed(let error): error
        }
    }

    private var separator: some View {
        Divider().padding(.leading, 49)
    }

    private var protectionNote: String {
        if !model.protectionRequested { return "阻止其他应用响应长按，需辅助功能权限" }
        if model.protectionActive { return "已保护长按，短按和拖动仍可使用" }
        return "尚未生效，请允许辅助功能后返回"
    }

    private var instructions: some View {
        VStack(spacing: 0) {
            Label("随声", systemImage: "waveform")
                .font(.system(size: 15, weight: .semibold))
                .frame(height: 40)
            HStack(spacing: 8) {
                if model.paused {
                    Text("中键听写已暂停").foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复听写", action: model.resume)
                } else {
                    Text("长按中键听写，原位松开复制，拖到标点上松开可直接写入。\n左键点标点可继续说。拖动横条移动标点栏，双击归位。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 5)
            .frame(minHeight: 44)
        }
    }

    private var holdPicker: some View {
        HStack(spacing: 2) {
            ForEach(HoldDuration.allCases) { item in
                let selected = model.hold == item
                Button(action: { model.hold = item }) {
                    Text(item.label)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .monospacedDigit()
                        .frame(width: 55, height: 23)
                        .foregroundStyle(selected ? Color.white : .primary)
                        .background(selected ? Color.jade : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("长按时间")
        .disabled(model.busy)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            SettingLine(icon: "mic", name: "麦克风", note: micNote, emphasized: model.microphone == .denied) {
                if model.microphone == .authorized {
                    Label("已允许", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
                } else if model.requestingAccess {
                    ProgressView().controlSize(.small)
                } else {
                    Button(model.microphone == .notDetermined ? "允许访问" : "打开系统设置",
                           action: model.askForMicrophone)
                        .buttonStyle(.glassProminent).tint(.jade)
                }
            }
            separator
            SettingLine(icon: "globe", name: "识别语言", note: languageNote) {
                HStack(spacing: 5) {
                    if case .failed = model.preparation {
                        Button(action: model.prepare) { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).help("重试").accessibilityLabel("重试下载")
                    }
                    Picker("识别语言", selection: Binding(get: { model.language }, set: model.choose)) {
                        ForEach(Language.allCases) { item in Text(item.title).tag(item) }
                    }
                    .labelsHidden().frame(width: 139).disabled(model.busy)
                }
            }
            separator
            SettingLine(icon: "timer", name: "长按时间") {
                holdPicker
            }
            separator
            SettingLine(icon: "text.cursor", name: "写入其他应用",
                        note: model.accessibilityAllowed ? "聚焦可编辑的输入框后即可写入" : "需要辅助功能权限，编辑窗口内可直接续写") {
                if model.accessibilityAllowed {
                    Label("已允许", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
                } else {
                    Button("前往授权", action: model.requestAccessibility)
                }
            }
            separator
            SettingLine(icon: "hand.raised", name: "防止长按误点", note: protectionNote) {
                HStack(spacing: 8) {
                    if model.protectionRequested && !model.protectionActive {
                        Button("去设置", action: model.showAccessibility)
                    }
                    Toggle("防止长按误点",
                           isOn: Binding(get: { model.protectionRequested }, set: model.setProtection))
                        .labelsHidden().toggleStyle(.switch).tint(.jade)
                        .disabled(model.busy || model.paused)
                }
            }
            separator
            SettingLine(icon: "power", name: "登录时启动") {
                HStack(spacing: 8) {
                    if model.loginStatus == .requiresApproval {
                        Button("前往批准", action: model.showLoginItems)
                    }
                    Toggle("登录时启动", isOn: Binding(get: { model.loginEnabled }, set: model.setLogin))
                        .labelsHidden().toggleStyle(.switch).tint(.jade)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.32 : 0.50),
                    in: RoundedRectangle(cornerRadius: 19, style: .continuous))
    }

    var body: some View {
        VStack(spacing: 0) {
            instructions
            rows.padding(.top, 9)
            HStack(spacing: 8) {
                Button(action: model.preview) {
                    Label("预览浮窗", systemImage: "cursorarrow.rays")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.glass).controlSize(.large).disabled(model.busy)
                Spacer()
                Button("完成", action: model.done)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .tint(model.microphone == .authorized ? .jade : .gray)
                    .controlSize(.large)
                    .help("关闭设置，在菜单栏继续运行")
            }
            .frame(height: 56)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 9)
        .frame(width: 456)
        .floatingGlass(radius: 26)
        .alert("无法更改启动设置",
               isPresented: Binding(get: { model.loginFailure != nil }, set: { if !$0 { model.loginFailure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(model.loginFailure ?? "") }
    }
}

@MainActor final class SettingsWindow {
    private let window: NSWindow

    init(model: SettingsModel) {
        let host = NSHostingView(rootView: SettingsView(model: model))
        host.safeAreaRegions = []
        let size = host.fittingSize
        window = NSWindow(contentRect: .init(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.title = "随声"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        window.center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func close() { window.close() }
    #if TESTING
    var testWindow: NSWindow { window }
    #endif
}
