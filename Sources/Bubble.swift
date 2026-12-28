import AppKit
import SwiftUI

extension Color {
    static let jade = Color(red: 0.028, green: 0.49, blue: 0.405)
    static let seafoam = Color(red: 0.43, green: 0.95, blue: 0.78)
}

/// One native material per floating surface. Preserve contrast on systems
/// that request opaque backgrounds or stronger outlines.
struct FloatingGlass: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    #if TESTING
    static var opaquePreview = false
    #endif

    private var opaque: Bool {
        #if TESTING
        if Self.opaquePreview { return true }
        #endif
        return reduceTransparency
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if opaque {
                content.background(Color(nsColor: .windowBackgroundColor), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        }
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(.primary.opacity(0.48))
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func floatingGlass(radius: CGFloat) -> some View { modifier(FloatingGlass(radius: radius)) }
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
    @Published var trackPaletteHover = false
    var clicked: (ReleaseAction) -> Void = { _ in }

    func highlight(_ action: ReleaseAction, blocked: Bool = false) {
        if action != highlighted { highlighted = action }
        if overDisabledWrite != blocked { overDisabledWrite = blocked }
    }
}

private struct ActionBar: View {
    @ObservedObject var feedback: ActionFeedback
    let state: BubbleState
    @Environment(\.colorScheme) private var scheme

    private func button(_ action: ReleaseAction, label: String, icon: String, color: Color) -> some View {
        let available = action != .write || state.writeAccess == .available
        let hovered = available && feedback.highlighted == action
        return Button {
            if state.clickable && available { feedback.clicked(action) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hovered ? .white : (available ? (action == .edit && scheme == .dark ? .seafoam : color) : .secondary))
                Text(label).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(hovered ? Color.white : (available ? Color.primary : Color.secondary))
            .frame(maxWidth: .infinity)
            .frame(height: ActionTargets.height)
            .background(hovered ? color : Color.primary.opacity(available ? 0.08 : 0.045), in: Capsule())
            .opacity(available ? 1 : 0.65)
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
            button(.cancel, label: "取消", icon: "xmark", color: .red)
            button(.edit, label: "编辑", icon: "pencil", color: .jade)
            button(.write, label: "写入", icon: "text.cursor", color: .blue)
                .help(state.writeAccess.help)
                .accessibilityHint(state.writeAccess.help)
        }
    }
}

/// The grip handles only left-button drags on its own small region. Middle
/// drags anywhere in the palette still belong to the dictation gesture.
private struct PaletteGrip: NSViewRepresentable {
    let side: PaletteSide
    let move: (CGPoint?, Bool) -> Void

    final class Handle: NSView {
        var move: (CGPoint?, Bool) -> Void = { _, _ in }
        private var offset: CGPoint?
        private var dragged = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var needsPanelToBecomeKey: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            dragged = false
            offset = nil
            if event.clickCount == 2 { move(nil, true); return }
            offset = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let offset, window != nil else { return }
            dragged = true
            // The palette is clamped manually. Never reconstruct a screen
            // position from a queued event and a window that has since moved.
            let p = NSEvent.mouseLocation
            move(CGPoint(x: p.x - offset.x, y: p.y - offset.y), false)
        }

        override func mouseUp(with event: NSEvent) {
            if dragged, let origin = window?.frame.origin { move(origin, true) }
            offset = nil
            dragged = false
        }
    }

    func makeNSView(context: Context) -> Handle {
        let handle = Handle()
        handle.toolTip = "拖动\(side.name)，双击归位"
        handle.move = move
        return handle
    }
    func updateNSView(_ view: Handle, context: Context) { view.move = move }
}

private struct SidePalette: View {
    let side: PaletteSide
    @ObservedObject var feedback: ActionFeedback
    let select: (PaletteKey) -> Void
    let move: (CGPoint?, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(.secondary.opacity(0.55))
                .frame(width: 16, height: 3)
                .frame(width: PalettePlacement.width, height: PalettePlacement.handle)
                .overlay(PaletteGrip(side: side, move: move))
            VStack(spacing: PalettePlacement.buttonGap) {
                ForEach(side.keys, id: \.self) { button($0) }
            }
            Spacer().frame(height: PalettePlacement.bottom)
        }
        .frame(width: PalettePlacement.width, height: PalettePlacement.size(for: side).height)
        .floatingGlass(radius: PalettePlacement.width / 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(side.name)
    }

    @ViewBuilder private func glyph(_ key: PaletteKey) -> some View {
        switch key {
        case .space, .deleteBackward:
            Image(systemName: key == .space ? "space" : "delete.left")
                .font(.system(size: 16, weight: .medium))
        case .mark(let mark):
            Text(verbatim: mark.rawValue)
                .font(.system(size: 19, weight: .semibold))
                .offset(x: mark == .period || mark == .comma ? 1 : 0,
                        y: mark == .period || mark == .comma ? -6 : 0)
        }
    }

    private func button(_ key: PaletteKey) -> some View {
        let action = ReleaseAction.key(key)
        let hot = feedback.highlighted == action
        let tint = key == .deleteBackward ? Color.red : Color.jade
        return Button {
            select(key)
        } label: {
            glyph(key)
                .foregroundStyle(hot ? Color.white : Color.primary)
                .frame(width: PalettePlacement.buttonWidth, height: PalettePlacement.buttonHeight)
                .background(hot ? tint : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard feedback.trackPaletteHover else { return }
            if inside { feedback.highlight(action) }
            else if feedback.highlighted == action { feedback.highlight(.copy) }
        }
        .accessibilityLabel(key.name)
        .help(key == .deleteBackward ? "退格删除" : "点击添加\(key.name)")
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
        let contentHeight = 78 + CGFloat(lines.count - 1) * 24
        guard state.phase.offersActions else { return contentHeight }
        return max(contentHeight + ActionTargets.extraHeight, PalettePlacement.height)
    }
    let abovePointer: Bool
    @ObservedObject var feedback: ActionFeedback
    @Environment(\.colorScheme) private var scheme

    init(state: BubbleState, levels: LevelHistory, feedback: ActionFeedback, abovePointer: Bool = true) {
        self.feedback = feedback
        self.abovePointer = abovePointer
        self.state = state
        self.levels = levels
        let text = state.text.isEmpty ? (state.phase == .example ? "预览文字已清空" : "请开始说话…") : state.text
        lines = Self.wrap(Self.showSpaces(text))
    }

    // A space at either edge would disappear when the preview wraps. Keep
    // the indicator out of the actual transcript, draft and pasteboard.
    static func showSpaces(_ input: String) -> String {
        guard input.first == " " || input.last == " " else { return input }
        let leading = input.prefix { $0 == " " }.count
        let rest = input.dropFirst(leading)
        let trailing = rest.reversed().prefix { $0 == " " }.count
        return String(repeating: "␣", count: leading) + rest.dropLast(trailing) +
            String(repeating: "␣", count: trailing)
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
        case .warning: .orange
        case .info: .secondary
        default: scheme == .dark ? .seafoam : .jade
        }
    }

    @ViewBuilder var indicator: some View {
        switch state.phase {
        case .preparing: Image(systemName: "mic")
        case .recording, .example: Meter(levels: levels)
        case .finishing: Image(systemName: "ellipsis.circle")
        case .copied, .written: Image(systemName: "checkmark.circle.fill")
        case .info, .weChatReview, .writeReview: Image(systemName: "info.circle")
        case .warning: Image(systemName: "exclamationmark.circle.fill")
        }
    }

    fileprivate var hint: String {
        if feedback.overDisabledWrite && state.writeAccess != .available {
            if state.writeAccess == .needsPermission { return "写入需辅助功能权限" }
            if state.writeAccess == .preparing { return "等待输入框 · 松开复制" }
            return "当前没有可写输入框"
        }
        if let trigger = state.trigger, feedback.highlighted == .key(.deleteBackward),
           state.clickedKey != .deleteBackward {
            if state.phase == .preparing || state.text.isEmpty { return state.deletion.hint(for: trigger) }
            if trigger == .menu { return "点击删除本段末字" }
            if state.text.dropFirst().isEmpty { return "松开清空本段" }
        }
        guard state.trigger == .middle else { return state.hint }
        switch feedback.highlighted {
        case .copy: return state.hint
        case .cancel: return "松开取消"
        case .edit: return "松开编辑"
        case .write: return state.writeAccess == .available ? "松开写入" : state.hint
        case .key(let key):
            if state.clickedKey == key {
                if state.text.isEmpty { return "松开结束本段" }
                if state.inDraft { return "松开插入" }
                if let reason = state.writeAccess.unavailableReason { return "\(reason) · 松开暂存" }
                return "松开写入"
            }
            let verb = key == .deleteBackward ? "退格" : "加\(key.name)"
            if state.inDraft { return "松开\(verb)并插入" }
            if let reason = state.writeAccess.unavailableReason { return "\(reason) · 松开暂存" }
            return "松开\(verb)并写入"
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                indicator.font(.system(size: 15, weight: .medium)).foregroundStyle(accent)
                Text(state.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                if state.phase.offersRecovery {
                    if state.phase == .writeReview {
                        Button("编辑") { feedback.clicked(.edit) }
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .buttonStyle(.plain)
                            .help("打开保留的文字，不会重复写入")
                    }
                    Button { feedback.clicked(.copy) } label: {
                        Label("复制全文", systemImage: "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.jade.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("如未写入，可复制后手动粘贴")
                } else if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(feedback.highlighted == .key(.deleteBackward) ? Color.primary : Color.secondary)
                }
            }
            .foregroundStyle(.primary)
            .frame(height: 19)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines.indices, id: \.self) { i in
                    Text(verbatim: lines[i])
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(state.text.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 22)
                }
            }
        }
        .accessibilityElement(children: state.phase.offersRecovery ? .contain : .combine)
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
        .floatingGlass(radius: GlassSurface.bubbleRadius)
    }
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BubbleHost<Face: View>: NSHostingView<Face> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

@MainActor final class BubbleController {
    private let levels = LevelHistory()
    private let feedback = ActionFeedback()
    private let panel: NSPanel
    private let left = makePanel(size: PalettePlacement.size(for: .left), title: "随声编辑栏")
    private let right = makePanel(size: PalettePlacement.size(for: .right), title: "随声标点栏")
    private let host: NSHostingView<BubbleFace>
    private var customOrigins: [PaletteSide: CGPoint] = [:]
    private var movingPalette: PaletteSide?
    private var exampleKeys: [PaletteKey] = []
    private var exampleText = ""
    private(set) var anchor = CGPoint.zero
    private(set) var abovePointer = true
    var onAction: (ReleaseAction) -> Void {
        get { feedback.clicked }
        set { feedback.clicked = newValue }
    }

    var targets: ActionTargets? {
        guard last?.phase.offersActions == true else { return nil }
        return ActionTargets(frame: panel.frame, left: left.frame, right: right.frame)
    }

    var reviewText: String? { last?.phase.offersRecovery == true ? last?.text : nil }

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

    private static func makePanel(size: CGSize, title: String) -> NSPanel {
        let panel = PassivePanel(contentRect: .init(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = title
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.isRestorable = false
        return panel
    }

    init() {
        panel = Self.makePanel(size: .init(width: BubbleFace.width, height: 78), title: "随声听写")
        host = BubbleHost(rootView: BubbleFace(state: .init(phase: .info, title: "", text: ""), levels: levels, feedback: feedback))
        host.sizingOptions = []
        panel.contentView = host
        GlassSurface.configure(panel, radius: GlassSurface.bubbleRadius)
        for side in PaletteSide.allCases {
            let palette = side == .left ? left : right
            let bar = SidePalette(side: side, feedback: feedback,
                select: { [weak self] key in self?.selectKey(key) },
                move: { [weak self] point, finished in self?.movePalette(side, to: point, finished: finished) })
            let content = BubbleHost(rootView: bar)
            content.sizingOptions = []
            palette.contentView = content
            GlassSurface.configure(palette, radius: PalettePlacement.width / 2)
        }
    }

    private var visibleFrame: CGRect {
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1100, height: 700)
    }

    // The preview stays local, including a press of Delete on an empty sample.
    func showExample(_ text: String) {
        exampleText = text
        let sample = exampleKeys.reduce(text) { ManualEdits.ending($0, with: $1) }
        show(.init(phase: .example, title: "浮窗预览", text: sample, hint: "试试两侧按钮 · 未录音"),
             dismissAfter: movingPalette == nil ? 6 : 30)
    }

    private func selectKey(_ key: PaletteKey) {
        guard let last, last.phase.offersActions else { return }
        if last.phase == .example {
            guard key != .deleteBackward || !last.text.isEmpty else { return }
            exampleKeys.append(key)
            showExample(exampleText)
        } else if last.clickable {
            feedback.clicked(.key(key))
        }
    }

    private func movePalette(_ side: PaletteSide, to origin: CGPoint?, finished: Bool) {
        guard let last, last.phase.offersActions else { return }
        let starting = movingPalette == nil && !finished
        movingPalette = finished ? nil : side
        if last.phase == .example && (starting || finished) { show(last, dismissAfter: finished ? 6 : 30) }
        if finished {
            let other = side == .left ? right : left
            if let origin, PalettePlacement.clamped(origin, for: side, visible: visibleFrame)
                .intersects(other.frame.insetBy(dx: -6, dy: -6)) {
                // Refuse the overlap without displacing the stationary bar.
                position(size: panel.frame.size, withPalette: true)
                return
            }
            customOrigins[side] = origin
            position(size: panel.frame.size, withPalette: true)
        } else if let origin {
            let palette = side == .left ? left : right
            let position = PalettePlacement.clamped(origin, for: side, visible: visibleFrame).origin
            if palette.frame.origin != position { palette.setFrameOrigin(position) }
        }
    }

    private func position(size: CGSize, withPalette: Bool) {
        let visible = visibleFrame
        var body = BubblePlacement.frame(for: size, pointer: anchor, visible: visible, abovePointer: abovePointer)
        if withPalette {
            let layout = PalettePlacement.frames(body: body, maxHeight: BubbleFace.maxHeight,
                                                  pointer: anchor, visible: visible, custom: customOrigins)
            body = layout.body
            if movingPalette != .left, left.frame != layout.left { left.setFrame(layout.left, display: true) }
            if movingPalette != .right, right.frame != layout.right { right.setFrame(layout.right, display: true) }
        }
        if panel.frame != body { panel.setFrame(body, display: true) }
    }

    func begin(at point: CGPoint) {
        dismissal?.cancel()
        anchor = point
        movingPalette = nil
        exampleKeys.removeAll()
        exampleText = ""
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
                movingPalette = nil
                left.orderOut(nil)
                right.orderOut(nil)
            } else if feedback.highlighted == .write || feedback.overDisabledWrite {
                // The pointer can be stationary while a web editor finishes loading.
                let ready = state.writeAccess == .available
                feedback.highlight(ready ? .write : .copy, blocked: !ready)
            }
            host.rootView = face
            let example = state.phase == .example
            let trackHover = example || state.trigger == .menu
            if feedback.trackPaletteHover != trackHover { feedback.trackPaletteHover = trackHover }
            for bar in [left, right] { bar.ignoresMouseEvents = !state.phase.offersActions || !(state.clickable || example) }
            position(size: CGSize(width: BubbleFace.width, height: face.height), withPalette: state.phase.offersActions)
            last = state
        }
        setAlpha(1)
        #if !TESTING
        if !panel.isVisible { panel.orderFrontRegardless() }
        if state.phase.offersActions {
            for bar in [left, right] where !bar.isVisible { bar.orderFrontRegardless() }
        }
        #endif
        if let seconds {
            dismissal = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(seconds))
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        for step in 1...9 {
                            try await Task.sleep(for: .milliseconds(16))
                            self?.setAlpha(1 - CGFloat(step) / 9)
                        }
                    }
                    try Task.checkCancellation()
                    self?.hide()
                } catch {}
            }
        }
    }

    private func setAlpha(_ value: CGFloat) {
        for window in [panel, left, right] { window.alphaValue = value }
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        for window in [panel, left, right] {
            window.orderOut(nil)
            window.ignoresMouseEvents = true
            window.alphaValue = 1
        }
        movingPalette = nil
        last = nil
        host.rootView = BubbleFace(state: .init(phase: .info, title: "", text: ""), levels: levels, feedback: feedback)
    }

    #if TESTING || FOCUS_TEST
    var testPanel: NSPanel { panel }
    var testPalette: NSPanel { right }
    var testEditPalette: NSPanel { left }
    func testSelectMark(_ mark: PunctuationMark) { testSelectKey(.mark(mark)) }
    func testSelectKey(_ key: PaletteKey) {
        let bar = key.side == .left ? left : right
        (bar.contentView as! NSHostingView<SidePalette>).rootView.select(key)
    }
    func testMovePalette(_ side: PaletteSide = .right, to point: CGPoint?, finished: Bool = true) {
        movePalette(side, to: point, finished: finished)
    }
    var testState: BubbleState? { last }
    var testHint: String { host.rootView.hint }
    var testHover: ReleaseAction { feedback.highlighted }
    var testOverDisabledWrite: Bool { feedback.overDisabledWrite }
    #endif
}
