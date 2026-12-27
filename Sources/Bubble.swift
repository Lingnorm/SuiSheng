import AppKit
import SwiftUI

extension Color {
    static let jade = Color(red: 0.028, green: 0.49, blue: 0.405)
    static let seafoam = Color(red: 0.43, green: 0.95, blue: 0.78)
    static let graphite = Color(red: 0.085, green: 0.113, blue: 0.124)
}

@MainActor final class LevelHistory: ObservableObject {
    @Published private(set) var samples = Array(repeating: 0.0, count: 7)

    func add(_ level: Double) {
        let previous = samples.last ?? 0
        samples = Array(samples.dropFirst()) + [max(level, previous * 0.68)]
    }

    func clear() { samples = Array(repeating: 0.0, count: 7) }
}

private struct Meter: View {
    @ObservedObject var levels: LevelHistory
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { index in
                Capsule().frame(width: 2.5, height: 3 + 15 * levels.samples[index])
            }
        }
        .frame(height: 19)
        .animation(reduceMotion ? nil : .linear(duration: 0.055), value: levels.samples)
        .accessibilityHidden(true)
    }
}

@MainActor final class ActionFeedback: ObservableObject {
    @Published var highlighted = ReleaseAction.copy
    @Published var overDisabledWrite = false
    var clicked: (ReleaseAction) -> Void = { _ in }

    func highlight(_ action: ReleaseAction, blocked: Bool = false) {
        if action != highlighted { highlighted = action }
        if overDisabledWrite != blocked { overDisabledWrite = blocked }
    }
}

private struct ActionBar: View {
    @ObservedObject var feedback: ActionFeedback
    let state: BubbleState

    private func button(_ action: ReleaseAction, label: String, icon: String, color: Color) -> some View {
        let available = action != .write || state.writeAccess == .available
        let color = available ? color : Color.white.opacity(0.73)
        let hovered = available && feedback.highlighted == action
        return Button {
            if state.clickable && available { feedback.clicked(action) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(label).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(hovered ? Color.graphite : color)
            .frame(maxWidth: .infinity)
            .frame(height: ActionTargets.height)
            .background(hovered ? color : color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(hovered ? 0 : 0.26), lineWidth: 0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .onHover { inside in
            guard state.trigger == .menu else { return }
            if !available {
                feedback.highlight(.copy, blocked: inside)
                return
            }
            if inside { feedback.highlight(action) }
            else if feedback.highlighted == action { feedback.highlight(.copy) }
        }
        .accessibilityLabel(label)
    }

    var body: some View {
        HStack(spacing: ActionTargets.gap) {
            button(.cancel, label: "取消", icon: "xmark", color: Color(red: 1, green: 0.66, blue: 0.64))
            button(.edit, label: "编辑", icon: "pencil", color: .seafoam)
            button(.write, label: "写入", icon: "text.cursor", color: Color(red: 0.59, green: 0.81, blue: 1))
                .help(state.writeAccess.help)
                .accessibilityHint(state.writeAccess.help)
        }
    }
}

struct BubbleFace: View {
    let state: BubbleState
    let levels: LevelHistory
    let lines: [String]
    static let width: CGFloat = 334
    static let maxHeight = 150 + ActionTargets.extraHeight
    var height: CGFloat {
        // Below the pointer, reserve four rows so the bottom buttons never
        // move out from under a user's mouse when partial results wrap.
        if !abovePointer && state.phase.offersActions { return Self.maxHeight }
        return 78 + CGFloat(lines.count - 1) * 24 + (state.phase.offersActions ? ActionTargets.extraHeight : 0)
    }
    let abovePointer: Bool
    @ObservedObject var feedback: ActionFeedback

    init(state: BubbleState, levels: LevelHistory, feedback: ActionFeedback, abovePointer: Bool = true) {
        self.feedback = feedback
        self.abovePointer = abovePointer
        self.state = state
        self.levels = levels
        let text = state.text.isEmpty ? "请开始说话…" : state.text
        lines = Self.wrap(text)
    }

    // Show the most recent lines. Multi-line SwiftUI truncation can hide the
    // newest words, and NSHostingView may report the previous fitting size.
    static func wrap(_ input: String) -> [String] {
        let suffix = String(input.suffix(400))
        let attributed = NSAttributedString(string: suffix, attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium)
        ])
        let setter = CTTypesetterCreateWithAttributedString(attributed)
        let raw = suffix as NSString
        var start = 0
        var rows = [String]()
        while start < raw.length {
            let count = CTTypesetterSuggestLineBreak(setter, start, width - 36)
            guard count > 0 else { break }
            let line = raw.substring(with: NSRange(location: start, length: count))
            rows.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            start += count
        }
        if rows.isEmpty { return [suffix] }
        if rows.count > 4 {
            rows = Array(rows.suffix(4))
            rows[0] = "…" + String(rows[0].dropFirst(2))
        }
        return rows
    }

    private var accent: Color {
        switch state.phase {
        case .warning: Color(red: 1, green: 0.77, blue: 0.45)
        case .info: .white.opacity(0.82)
        default: .seafoam
        }
    }

    @ViewBuilder var indicator: some View {
        switch state.phase {
        case .preparing: Image(systemName: "mic")
        case .recording, .example: Meter(levels: levels)
        case .finishing: Image(systemName: "ellipsis.circle")
        case .copied, .written: Image(systemName: "checkmark.circle.fill")
        case .info, .weChatReview: Image(systemName: "info.circle")
        case .warning: Image(systemName: "exclamationmark.circle.fill")
        }
    }

    private var hint: String {
        if feedback.overDisabledWrite && state.writeAccess != .available {
            if state.writeAccess == .needsPermission { return "写入需辅助功能权限" }
            if state.writeAccess == .preparing { return "等待输入框 · 松开复制" }
            return "当前没有可写输入框"
        }
        guard state.trigger == .middle else { return state.hint }
        switch feedback.highlighted {
        case .copy: return state.hint
        case .cancel: return "松开取消"
        case .edit: return "松开编辑"
        case .write: return state.writeAccess == .available ? "松开写入" : state.hint
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                indicator.font(.system(size: 15, weight: .medium))
                Text(state.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                if state.phase == .weChatReview {
                    Button { feedback.clicked(.copy) } label: {
                        Label("复制全文", systemImage: "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.seafoam.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("如果微信没有显示文字，可复制后手动粘贴")
                } else if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .foregroundStyle(accent)
            .frame(height: 19)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines.indices, id: \.self) { i in
                    Text(verbatim: lines[i])
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(state.text.isEmpty ? 0.58 : 0.97))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 22)
                }
            }
        }
        .accessibilityElement(children: state.phase == .weChatReview ? .contain : .combine)
    }

    var body: some View {
        VStack(spacing: ActionTargets.gap) {
            content.frame(maxHeight: .infinity, alignment: .topLeading)
            if state.phase.offersActions {
                ActionBar(feedback: feedback, state: state)
            }
        }
        .padding(.horizontal, ActionTargets.insetX)
        .padding(.vertical, ActionTargets.insetY)
        .frame(width: Self.width, height: height)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(
                LinearGradient(colors: [Color(red: 0.09, green: 0.17, blue: 0.175), .graphite],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            shape.strokeBorder(.white.opacity(0.17), lineWidth: 0.8)
        }
    }
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BubbleHost: NSHostingView<BubbleFace> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

@MainActor final class BubbleController {
    private let levels = LevelHistory()
    private let feedback = ActionFeedback()
    private let panel: NSPanel
    private let host: NSHostingView<BubbleFace>
    private(set) var anchor = CGPoint.zero
    private(set) var abovePointer = true
    var onAction: (ReleaseAction) -> Void {
        get { feedback.clicked }
        set { feedback.clicked = newValue }
    }

    var targets: ActionTargets? {
        guard last?.phase.offersActions == true else { return nil }
        return ActionTargets(frame: panel.frame)
    }

    var reviewText: String? { last?.phase == .weChatReview ? last?.text : nil }

    func action(at point: CGPoint) -> ReleaseAction {
        let action = targets?.resolve(point) ?? .copy
        if action == .write && last?.writeAccess != .available { return .copy }
        return action
    }

    func hover(at point: CGPoint) {
        guard let targets else { return }
        let action = action(at: point)
        feedback.highlight(action, blocked: action == .copy && targets.write.contains(point))
    }
    private var dismissal: Task<Void, Never>?
    private var last: BubbleState?

    init() {
        panel = PassivePanel(contentRect: .init(x: 0, y: 0, width: BubbleFace.width, height: 78),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.isRestorable = false
        host = BubbleHost(rootView: BubbleFace(state: .init(phase: .info, title: "", text: ""), levels: levels, feedback: feedback))
        host.sizingOptions = []
        panel.contentView = host
    }

    func begin(at point: CGPoint) {
        dismissal?.cancel()
        anchor = point
        // Reserve space on one side for the entire hold. Growth goes away
        // from the pointer, keeping all three drop targets stationary.
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        abovePointer = point.y + 20 + BubbleFace.maxHeight <= (screen?.visibleFrame.maxY ?? 700) - 10
        feedback.highlight(.copy)
        levels.clear()
        last = nil
    }

    func meter(_ level: Double) { levels.add(level) }

    func show(_ state: BubbleState, dismissAfter seconds: Double? = nil) {
        dismissal?.cancel()
        if last != state {
            let face = BubbleFace(state: state, levels: levels, feedback: feedback, abovePointer: abovePointer)
            panel.ignoresMouseEvents = !state.clickable
            if !state.phase.offersActions {
                feedback.highlight(.copy)
            } else if feedback.highlighted == .write || feedback.overDisabledWrite {
                // The pointer can be stationary while a web editor finishes loading.
                let ready = state.writeAccess == .available
                feedback.highlight(ready ? .write : .copy, blocked: !ready)
            }
            host.rootView = face
            let size = CGSize(width: BubbleFace.width, height: face.height)
            let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1100, height: 700)
            let rect = BubblePlacement.frame(for: size, pointer: anchor, visible: visible, abovePointer: abovePointer)
            if panel.frame != rect { panel.setFrame(rect, display: true) }
            last = state
        }
        panel.alphaValue = 1
        #if !TESTING
        if !panel.isVisible { panel.orderFrontRegardless() }
        #endif
        if let seconds {
            dismissal = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(seconds))
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        for step in 1...9 {
                            try await Task.sleep(for: .milliseconds(16))
                            self?.panel.alphaValue = 1 - CGFloat(step) / 9
                        }
                    }
                    try Task.checkCancellation()
                    self?.hide()
                } catch {}
            }
        }
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel.orderOut(nil)
        last = nil
        host.rootView = BubbleFace(state: .init(phase: .info, title: "", text: ""), levels: levels, feedback: feedback)
    }

    #if TESTING
    var testPanel: NSPanel { panel }
    var testState: BubbleState? { last }
    var testHover: ReleaseAction { feedback.highlighted }
    var testOverDisabledWrite: Bool { feedback.overDisabledWrite }
    #endif
}
