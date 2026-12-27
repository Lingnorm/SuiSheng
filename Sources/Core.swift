import Foundation
import CoreGraphics

enum Language: String, CaseIterable, Identifiable, Sendable {
    case mandarin = "zh_CN", english = "en_US", cantonese = "yue_CN", taiwan = "zh_TW", japanese = "ja_JP"

    var id: Self { self }
    var locale: Locale { Locale(identifier: rawValue) }

    var title: String {
        switch self {
        case .mandarin: "普通话（简体）"
        case .english: "英语（美国）"
        case .cantonese: "粤语（简体）"
        case .taiwan: "国语（繁体）"
        case .japanese: "日语"
        }
    }
}

enum HoldDuration: Int, CaseIterable, Identifiable, Sendable {
    case quick = 200, normal = 350, relaxed = 500, long = 800
    var id: Self { self }
    var seconds: Double { Double(rawValue) / 1_000 }
    var label: String { "\(seconds) 秒" }
}

/// Middle drags that start before the threshold are left to the frontmost app.
struct HoldGesture {
    enum State: Equatable { case idle, pressed(CGPoint), listening }
    enum Action: Equatable { case none, arm, disarm, begin, finish }
    private(set) var state: State = .idle
    static let slop: CGFloat = 10

    mutating func press(button: Int, at point: CGPoint) -> Action {
        guard button == 2, state == .idle else { return .none }
        state = .pressed(point)
        return .arm
    }

    mutating func move(to point: CGPoint) -> Action {
        guard case let .pressed(anchor) = state,
              hypot(anchor.x - point.x, anchor.y - point.y) > Self.slop else { return .none }
        state = .idle
        return .disarm
    }

    mutating func threshold(at point: CGPoint, stillDown: Bool) -> Action {
        guard case .pressed = state else { return .none }
        guard stillDown, move(to: point) == .none else {
            state = .idle
            return .disarm
        }
        state = .listening
        return .begin
    }

    mutating func release(button: Int) -> Action {
        guard button == 2 else { return .none }
        defer { state = .idle }
        switch state {
        case .idle: return .none
        case .pressed: return .disarm
        case .listening: return .finish
        }
    }

    mutating func reset() { state = .idle }
}

struct Transcript {
    private(set) var confirmed = ""
    private(set) var partial = ""

    // Each progressive result replaces the unstable suffix, not the previous sentence.
    mutating func receive(_ text: String, final: Bool) {
        if final {
            confirmed += text
            partial = ""
        } else {
            partial = text
        }
    }

    var text: String { Self.clean(confirmed + partial) }

    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.replacingOccurrences(of: #"[ \t\u00A0\u3000]+([，。、：；？！）》】」』…])"#,
                                           with: "$1", options: .regularExpression)
    }

    static func meaningful(_ text: String) -> Bool {
        text.rangeOfCharacter(from: .alphanumerics) != nil
    }
}

enum BubblePlacement {
    static func frame(for size: CGSize, pointer: CGPoint, visible: CGRect, abovePointer: Bool? = nil) -> CGRect {
        let area = visible.insetBy(dx: 10, dy: 10)
        let width = min(size.width, max(area.width, 1))
        let height = min(size.height, max(area.height, 1))
        let x = min(max(pointer.x - width / 2, area.minX), area.maxX - width)
        let above = pointer.y + 20
        let below = pointer.y - height - 26
        let useAbove = abovePointer ?? (above + height <= area.maxY)
        let preferred = useAbove ? above : below
        let y = min(max(preferred, area.minY), area.maxY - height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }
}

enum ReleaseAction: Equatable, Sendable { case copy, cancel, edit, write }

enum WriteAccess: Equatable, Sendable {
    case available, preparing, noTarget, needsPermission

    var help: String {
        switch self {
        case .available: "直接插入到光标处，替换选中的文字"
        case .preparing: "正在获取输入框，请等「写入」亮起后再松开"
        case .noTarget: "请先将光标放在可编辑的输入框内"
        case .needsPermission: "在随声设置中允许辅助功能后，可写入其他应用"
        }
    }
}

/// Point geometry shared by the SwiftUI controls and the global mouse release
/// handler. AppKit uses a bottom-left screen origin, even on secondary displays.
struct ActionTargets {
    static let insetX: CGFloat = 17
    static let insetY: CGFloat = 14
    static let gap: CGFloat = 10
    static let height: CGFloat = 34
    static let extraHeight = height + gap
    let cancel: CGRect
    let edit: CGRect
    let write: CGRect

    init(frame: CGRect) {
        let width = (frame.width - 2 * Self.insetX - 2 * Self.gap) / 3
        let y = frame.minY + Self.insetY
        cancel = CGRect(x: frame.minX + Self.insetX, y: y, width: width, height: Self.height)
        edit = CGRect(x: frame.midX - width / 2, y: y, width: width, height: Self.height)
        write = CGRect(x: frame.maxX - Self.insetX - width, y: y, width: width, height: Self.height)
    }

    func resolve(_ point: CGPoint) -> ReleaseAction {
        if cancel.contains(point) { return .cancel }
        if edit.contains(point) { return .edit }
        if write.contains(point) { return .write }
        return .copy
    }
}

enum DictationFailure: LocalizedError, Equatable, Sendable {
    case unsupported, assets, noInput, interrupted, format, busy, recognition, timeout
    var errorDescription: String? {
        switch self {
        case .unsupported: "此设备不支持该语言，请切换语言"
        case .assets: "语言包准备失败，请检查网络后重试"
        case .noInput: "无法启用麦克风，请检查声音输入设置"
        case .interrupted: "麦克风输入中断，请重试"
        case .format: "音频格式不兼容，请切换输入设备"
        case .busy: "音频处理繁忙，请稍后重试"
        case .recognition: "识别未完成，请再试一次"
        case .timeout: "识别超时，请再试一次"
        }
    }
}

enum CaptureTrigger: Equatable, Sendable { case middle, menu }
enum OverlayPhase: Equatable, Sendable {
    case preparing, recording, finishing, copied, written, weChatReview, info, warning, example
    var offersActions: Bool { self == .preparing || self == .recording || self == .example }
}

struct BubbleState: Equatable, Sendable {
    var phase: OverlayPhase
    var title: String
    var text: String
    var hint = ""
    var trigger: CaptureTrigger?
    var writeAccess: WriteAccess = .noTarget
    var clickable: Bool { (phase.offersActions && trigger != nil) || phase == .weChatReview }
}
