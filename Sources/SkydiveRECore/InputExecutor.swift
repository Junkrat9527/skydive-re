import Foundation
import AppKit
import Darwin
import Carbon
import CoreGraphics
import ApplicationServices

public enum PasswordFieldDetector {
    /// 尽力而为：通过 Accessibility 检查系统当前焦点元素是否为密码框（AXSecureTextField）。
    /// 未授权辅助功能时直接返回 false，不弹窗。
    public static func isFocusedSecureTextField() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused)
        guard status == .success, let focusedElement = focused else { return false }
        let element = unsafeBitCast(focusedElement, to: AXUIElement.self)
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        if let subroleString = subrole as? String, subroleString == "AXSecureTextField" {
            return true
        }
        if let roleString = role as? String, roleString == "AXSecureTextField" {
            return true
        }
        return false
    }
}

public struct SafetyContext: Equatable, Sendable {
    public let frontmostBundleID: String?
    public let frontmostName: String?
    public let secureInput: Bool
    public let focusedIsSecureTextField: Bool
    public let screenBounds: CGRect
    /// 当前指针的全局屏幕点（点，左上原点）；用于 clickAtCursor / dragFromCursor 边界校验。
    public let pointerLocation: CGPoint?
    /// 各在线显示器的全局 bounds；为空时回退到 screenBounds。
    public let displayBounds: [CGRect]

    public init(
        frontmostBundleID: String?,
        frontmostName: String?,
        secureInput: Bool,
        focusedIsSecureTextField: Bool = false,
        screenBounds: CGRect,
        pointerLocation: CGPoint? = nil,
        displayBounds: [CGRect] = []
    ) {
        self.frontmostBundleID = frontmostBundleID
        self.frontmostName = frontmostName
        self.secureInput = secureInput
        self.focusedIsSecureTextField = focusedIsSecureTextField
        self.screenBounds = screenBounds
        self.pointerLocation = pointerLocation
        self.displayBounds = displayBounds
    }

    public static func live() -> SafetyContext {
        let app = NSWorkspace.shared.frontmostApplication
        let displays = ScreenCaptureService.onlineDisplays()
        return SafetyContext(
            frontmostBundleID: app?.bundleIdentifier,
            frontmostName: app?.localizedName,
            secureInput: IsSecureEventInputEnabled(),
            focusedIsSecureTextField: PasswordFieldDetector.isFocusedSecureTextField(),
            screenBounds: displays.isEmpty ? ScreenCaptureService.unionDisplayBounds() : displays.reduce(CGRect.null) { $0.union($1.bounds) },
            pointerLocation: ScreenCaptureService.pointerLocation(),
            displayBounds: displays.map(\.bounds)
        )
    }
}

public enum SafetyDecision: Equatable, Sendable {
    case allow
    case block(String)
}

/// 基础安全闸门：不追加登录/安全/密码控件操作，拒绝安全输入/密码框键鼠注入，限制危险动作规模。
public struct SafetyGate: Equatable, Sendable {
    /// 单条纯 wait/sleep 的默认上限（毫秒）。放宽到 120 秒，覆盖加载/动画/云游戏等待；
    /// 等待过程按 50ms 分片，仍可被停止/取消即时中断。
    public static let defaultMaxWaitMs = 120_000
    /// 极端防失控软上限（不是安全阻断）：正常多动作批处理不再受 32 条限制；
    /// 仅当单轮注入动作极端多时才由执行层静默截断本轮剩余动作，下一轮继续，不终止任务、不报红。
    public static let defaultMaxActionsPerStep = 2048
    public var maxActionsPerStep: Int
    public var maxWaitMs: Int
    public var maxTypeLength: Int
    public var protectedBundleIDs: Set<String>

    public init(
        maxActionsPerStep: Int = SafetyGate.defaultMaxActionsPerStep,
        maxWaitMs: Int = SafetyGate.defaultMaxWaitMs,
        maxTypeLength: Int = 20_000,
        protectedBundleIDs: Set<String> = SafetyGate.defaultProtectedBundleIDs
    ) {
        self.maxActionsPerStep = maxActionsPerStep
        self.maxWaitMs = maxWaitMs
        self.maxTypeLength = maxTypeLength
        self.protectedBundleIDs = protectedBundleIDs
    }

    public static let defaultProtectedBundleIDs: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.loginwindow",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.1password.1password7",
        "com.bitwarden.desktop",
        "com.dashlane.dashlane"
    ]

    public static func isDangerousSystemKeyCombo(_ rawName: String) -> Bool {
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        let tokenList = normalized.split(separator: "+").map(String.init)
        let tokens = Set(tokenList)
        let hasCmd = !tokens.isDisjoint(with: ["cmd", "command", "meta"])
        let hasOpt = !tokens.isDisjoint(with: ["opt", "option", "alt"])
        let hasCtrl = !tokens.isDisjoint(with: ["ctrl", "control"])
        let hasShift = tokens.contains("shift")
        let key = tokenList.last ?? ""
        // 强制退出 / 锁屏 / 注销 / 关机类系统快捷键保守拒绝
        if hasCmd && hasOpt && (key == "escape" || key == "esc") { return true }
        if hasCmd && hasCtrl && key == "q" { return true }
        if hasCmd && hasShift && key == "q" { return true }
        if hasCtrl && key == "power" { return true }
        if hasCmd && hasCtrl && key == "power" { return true }
        if hasCmd && hasOpt && key == "power" { return true }
        return false
    }

    /// 不注入键鼠或用于安全收尾/只读查询的动作：不受单轮动作数上限约束。
    /// done/stop 负责结束语义，release/releaseMouse 防止按键卡住，其余为只读或本地状态操作。
    public static func isExemptFromActionLimit(_ action: Action) -> Bool {
        switch action {
        case .done, .taskStopped, .release, .releaseMouse, .inspect, .clearAnnotations,
             .axQuery, .axActions,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink,
             .clearAnnotationsOn, .canvasOperation, .taskActivate, .taskDismiss:
            return true
        default:
            return false
        }
    }

    /// 执行层是否应把该动作视为“单轮动作数超限”。与 evaluate 共用同一豁免清单，
    /// 便于流式执行在到达上限时安全截断本轮剩余命令，而不是把整个任务判成安全阻断。
    public func wouldExceedActionLimit(_ action: Action, index: Int) -> Bool {
        index >= maxActionsPerStep && !Self.isExemptFromActionLimit(action)
    }

    public func evaluate(action: Action, index: Int, total: Int, context: SafetyContext, pointerLocation: CGPoint? = nil) -> SafetyDecision {
        // 非注入/清理类动作始终放行（即便本轮已达动作上限），避免按键卡住或丢失结束/只读语义。
        if Self.isExemptFromActionLimit(action) {
            return .allow
        }
        // 单轮动作数不做硬阻断：正常批量动作直接执行；极端上限只在执行层软截断。
        if case .wait(let ms) = action {
            if ms < 0 || ms > maxWaitMs {
                return .block("wait \(ms)ms 超出允许范围 0...\(maxWaitMs)ms")
            }
            return .allow
        }

        let bundle = context.frontmostBundleID ?? ""
        let isProtected = protectedBundleIDs.contains(bundle)
        let protectedMessage = "前台是受保护的登录/钥匙串/密码管理器界面（\(context.frontmostName ?? bundle)），拒绝执行"

        // 密码框或系统安全输入：拒绝键鼠注入（inspect/wait/release/done 除外，上面已放行）
        if context.focusedIsSecureTextField {
            return .block("前台焦点位于密码/安全输入框（AXSecureTextField），拒绝键鼠注入")
        }
        if context.secureInput {
            return .block("系统处于安全输入（Secure Input）模式，拒绝键鼠注入")
        }
        if isProtected {
            return .block(protectedMessage)
        }

        switch action {
        case .type(let text):
            if text.utf16.count > maxTypeLength {
                return .block("type 文本长度 \(text.utf16.count) 超过上限 \(maxTypeLength)")
            }
            return .allow
        case .key(let name):
            if SafetyGate.isDangerousSystemKeyCombo(name) {
                return .block("拒绝危险系统快捷键：\(name)")
            }
            return .allow
        case .hold(let name):
            if SafetyGate.isDangerousSystemKeyCombo(name) {
                return .block("拒绝危险系统快捷键：\(name)")
            }
            return .allow
        case .click(let x, let y), .doubleClick(let x, let y), .rightClick(let x, let y),
             .middleClick(let x, let y), .clickCount(let x, let y, _, _, _),
             .confirmAction(let x, let y, _):
            return checkBounds(x: x, y: y, context: context)
        case .clickAtCursor(let button, let count, let pressMs):
            guard ["left", "right", "middle"].contains(button) else { return .block("不支持的鼠标键: \(button)") }
            guard count >= 1, count <= 5 else { return .block("click count 超出范围 1...5") }
            guard pressMs >= 0, pressMs <= 2000 else { return .block("click press_ms 超出范围 0...2000") }
            guard let pointer = pointerLocation ?? context.pointerLocation else {
                return .block("无法获取当前指针位置，拒绝 click_at_cursor")
            }
            return checkDisplayBounds(x: Double(pointer.x), y: Double(pointer.y), context: context)
        case .dragFromCursor(let toX, let toY, let dx, let dy, let button):
            guard ["left", "right", "middle"].contains(button) else { return .block("不支持的鼠标键: \(button)") }
            if let toX, let toY {
                let decision = checkDisplayBounds(x: toX, y: toY, context: context)
                if case .block = decision { return decision }
            } else if let dx, let dy {
                guard dx.isFinite, dy.isFinite, abs(dx) <= 10_000, abs(dy) <= 10_000 else {
                    return .block("拖拽距离过大或非法: dx=\(dx), dy=\(dy)")
                }
                guard let start = pointerLocation ?? context.pointerLocation else {
                    return .block("无法获取当前指针位置，拒绝 drag_from_cursor")
                }
                let end = CGPoint(x: start.x + CGFloat(dx), y: start.y + CGFloat(dy))
                let decision = checkDisplayBounds(x: Double(end.x), y: Double(end.y), context: context)
                if case .block = decision { return decision }
            } else {
                return .block("drag_from_cursor 缺少目标坐标或位移")
            }
            return .allow
        case .move(let x, let y):
            return checkBounds(x: x, y: y, context: context)
        case .moveRelative(let dx, let dy):
            guard dx.isFinite, dy.isFinite, abs(dx) <= 10_000, abs(dy) <= 10_000 else {
                return .block("相对移动距离过大或非法: dx=\(dx), dy=\(dy)")
            }
            return .allow
        case .moveAxes(let xAxis, let yAxis):
            for axis in [xAxis, yAxis] {
                if case .relative(let delta)? = axis {
                    guard delta.isFinite, abs(delta) <= 10_000 else {
                        return .block("相对移动距离过大或非法: \(delta)（上限 10000pt）")
                    }
                } else if case .absolute(let value)? = axis {
                    guard value.isFinite else { return .block("移动坐标非法: \(value)") }
                }
            }
            let needsPointer = [xAxis, yAxis].contains { axis in
                switch axis {
                case .relative?, nil: return true
                case .absolute?: return false
                }
            }
            var pointer: CGPoint?
            if needsPointer {
                pointer = pointerLocation ?? context.pointerLocation
                guard pointer != nil else {
                    return .block("无法获取当前指针位置，请重新观察后重试 move")
                }
            }
            let resolvedX: Double
            switch xAxis {
            case .absolute(let value)?:
                resolvedX = value
            case .relative(let delta)?:
                resolvedX = Double(pointer!.x) + delta
            case nil:
                resolvedX = Double(pointer!.x)
            }
            let resolvedY: Double
            switch yAxis {
            case .absolute(let value)?:
                resolvedY = value
            case .relative(let delta)?:
                resolvedY = Double(pointer!.y) + delta
            case nil:
                resolvedY = Double(pointer!.y)
            }
            guard resolvedX.isFinite, resolvedY.isFinite else {
                return .block("move 最终坐标非法")
            }
            return checkDisplayBounds(x: resolvedX, y: resolvedY, context: context)
        case .drag(let fromX, let fromY, let toX, let toY):
            let first = checkBounds(x: fromX, y: fromY, context: context)
            if case .block = first { return first }
            return checkBounds(x: toX, y: toY, context: context)
        case .dragWithButton(let fromX, let fromY, let toX, let toY, let button):
            guard ["left", "right", "middle"].contains(button) else {
                return .block("不支持的鼠标键: \(button)")
            }
            let first = checkBounds(x: fromX, y: fromY, context: context)
            if case .block = first { return first }
            return checkBounds(x: toX, y: toY, context: context)
        case .dragPath(let points, _):
            guard !points.isEmpty else { return .block("drag_path 路径为空") }
            for point in points {
                let decision = checkBounds(x: Double(point.x), y: Double(point.y), context: context)
                if case .block = decision { return decision }
            }
            return .allow
        case .holdMouse(let button):
            return ["left", "right", "middle"].contains(button) ? .allow : .block("不支持的鼠标键: \(button)")
        case .clipboardWrite(let text):
            if text.utf16.count > max(maxTypeLength, 100_000) {
                return .block("clipboard_write 文本过长")
            }
            return .allow
        case .screenshotRegion(let x, let y, let width, let height, _, _):
            guard width.isFinite, height.isFinite, width > 0, height > 0 else {
                return .block("screenshot_region 宽高必须为正")
            }
            let rectDecision = checkBounds(x: x, y: y, context: context)
            if case .block = rectDecision { return rectDecision }
            let endDecision = checkBounds(x: x + width, y: y + height, context: context)
            if case .block = endDecision { return endDecision }
            return .allow
        case .focus(let target, _):
            let normalized = FocusService.normalize(target)
            guard FocusService.supportedTargets.contains(normalized) else {
                return .block("不支持的焦点目标: \(target)")
            }
            return .allow
        case .drawArrow(let fromX, let fromY, let toX, let toY, _):
            let first = checkBounds(x: fromX, y: fromY, context: context)
            if case .block = first { return first }
            return checkBounds(x: toX, y: toY, context: context)
        case .drawArrowStyled(let fromX, let fromY, let toX, let toY, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            let first = checkBounds(x: fromX, y: fromY, context: context)
            if case .block = first { return first }
            return checkBounds(x: toX, y: toY, context: context)
        case .drawText(let x, let y, let text, _, let size):
            if text.count > 500 { return .block("draw_text 文本过长") }
            guard size >= 8, size <= 160 else { return .block("draw_text 字号超出范围 8...160") }
            return checkBounds(x: x, y: y, context: context)
        case .drawTextStyled(let x, let y, let text, _, let size, let background, let alignment, let opacity):
            if text.count > 500 { return .block("draw_text 文本过长") }
            guard size >= 8, size <= 160 else { return .block("draw_text 字号超出范围 8...160") }
            guard ["left", "center", "right"].contains(alignment) else { return .block("draw_text alignment 非法: \(alignment)") }
            if let background, background.count > 64 { return .block("draw_text background 过长") }
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            return checkBounds(x: x, y: y, context: context)
        case .drawLine(let fromX, let fromY, let toX, let toY, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            let first = checkBounds(x: fromX, y: fromY, context: context)
            if case .block = first { return first }
            return checkBounds(x: toX, y: toY, context: context)
        case .drawRect(let x, let y, let width, let height, _, let lineWidth, let opacity),
             .drawEllipse(let x, let y, let width, let height, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            return checkAnnotationRect(x: x, y: y, width: width, height: height, context: context)
        case .drawHighlight(let x, let y, let width, let height, _, let opacity):
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            return checkAnnotationRect(x: x, y: y, width: width, height: height, context: context)
        case .drawPath(let points, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            guard !points.isEmpty else { return .block("draw_path 路径为空") }
            guard points.count <= 4000 else { return .block("draw_path 点数过多（\(points.count) > 4000）") }
            for point in points {
                let decision = checkBounds(x: Double(point.x), y: Double(point.y), context: context)
                if case .block = decision { return decision }
            }
            return .allow
        case .drawPlatter(let x, let y, let width, let height, _, let opacity, let cornerRadius):
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            if let cornerRadius, (!cornerRadius.isFinite || cornerRadius < 0 || cornerRadius > 10_000) {
                return .block("platter 圆角半径非法：\(cornerRadius)")
            }
            return checkAnnotationRect(x: x, y: y, width: width, height: height, context: context)
        case .drawArc(let centerX, let centerY, let radius, _, _, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            guard radius.isFinite, radius > 0, radius <= 100_000 else { return .block("arc 半径非法：\(radius)") }
            let rectDecision = checkAnnotationRect(x: centerX - radius, y: centerY - radius, width: radius * 2, height: radius * 2, context: context)
            if case .block = rectDecision { return rectDecision }
            return .allow
        case .drawAngle(let vertexX, let vertexY, let degrees, let radius, _, let lineWidth, let opacity):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            guard degrees.isFinite, (-360...360).contains(degrees) else { return .block("angle degrees 超出范围 -360...360") }
            if let radius, (!radius.isFinite || radius <= 0 || radius > 100_000) {
                return .block("angle 半径非法：\(radius)")
            }
            if let vertexX, let vertexY {
                let decision = checkBounds(x: vertexX, y: vertexY, context: context)
                if case .block = decision { return decision }
                let r = radius ?? 120
                let end1 = CGPoint(x: vertexX + r, y: vertexY)
                let end2 = CGPoint(x: vertexX + r * cos(degrees * .pi / 180), y: vertexY + r * sin(degrees * .pi / 180))
                let d1 = checkDisplayBounds(x: Double(end1.x), y: Double(end1.y), context: context)
                if case .block = d1 { return d1 }
                return checkDisplayBounds(x: Double(end2.x), y: Double(end2.y), context: context)
            }
            return .allow
        case .drawInk(_, _, let points, _, let lineWidth, let opacity, _):
            if let style = checkAnnotationStyle(lineWidth: lineWidth, opacity: opacity) { return style }
            guard points.count <= 4000 else { return .block("draw_ink 点数过多（\(points.count) > 4000）") }
            for point in points {
                let decision = checkBounds(x: Double(point.x), y: Double(point.y), context: context)
                if case .block = decision { return decision }
            }
            return .allow
        case .clearAnnotationsOn:
            return .allow
        case .canvasOperation:
            return .allow
        case .taskActivate, .taskDismiss:
            return .allow
        case .drawBadge(let x, let y, let number, _, let size, let opacity):
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            if let number, number <= 0 { return .block("draw_badge number 必须为正整数") }
            guard size >= 12, size <= 120 else { return .block("draw_badge 尺寸超出范围 12...120") }
            return checkBounds(x: x, y: y, context: context)
        case .spotlight(let x, let y, let width, let height, let opacity):
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            return checkAnnotationRect(x: x, y: y, width: width, height: height, context: context)
        case .dimScreen(let x, let y, let width, let height, let opacity):
            if let style = checkAnnotationStyle(lineWidth: 4, opacity: opacity) { return style }
            if let x, let y, let width, let height {
                return checkAnnotationRect(x: x, y: y, width: width, height: height, context: context)
            }
            return .allow
        case .removeAnnotation(let id):
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 128 else { return .block("remove_annotation id 非法") }
            return .allow
        case .invertScreen(let x, let y, let width, let height):
            if let x, let y, let width, let height {
                guard width > 0, height > 0 else { return .block("invert_screen 区域宽高必须为正") }
                let first = checkBounds(x: x, y: y, context: context)
                if case .block = first { return first }
                return checkBounds(x: x + width, y: y + height, context: context)
            }
            return .allow
        case .axSetValue(_, let value):
            if value.utf16.count > maxTypeLength {
                return .block("ax_set_value 文本长度 \(value.utf16.count) 超过上限 \(maxTypeLength)")
            }
            return .allow
        case .axPress, .axFocus, .axSelect, .axShowMenu, .axConfirm, .axRaiseWindow:
            return .allow
        case .scroll, .wait, .inspect, .release, .releaseMouse, .clipboardRead, .clipboardClear, .clearAnnotations,
             .undoAnnotation, .redoAnnotation, .taskStopped, .done,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink, .axQuery, .axActions:
            return .allow
        }
    }

    private func checkAnnotationStyle(lineWidth: Double, opacity: Double) -> SafetyDecision? {
        guard lineWidth.isFinite, lineWidth >= 0.5, lineWidth <= 64 else {
            return .block("批注线宽超出范围 0.5...64")
        }
        guard opacity.isFinite, opacity >= 0, opacity <= 1 else {
            return .block("批注透明度超出范围 0...1")
        }
        return nil
    }

    private func checkAnnotationRect(x: Double, y: Double, width: Double, height: Double, context: SafetyContext) -> SafetyDecision {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
            return .block("批注区域坐标/宽高非法")
        }
        let first = checkBounds(x: x, y: y, context: context)
        if case .block = first { return first }
        return checkBounds(x: x + width, y: y + height, context: context)
    }

    private func checkBounds(x: Double, y: Double, context: SafetyContext) -> SafetyDecision {
        let bounds = context.screenBounds.insetBy(dx: -2, dy: -2)
        guard x.isFinite, y.isFinite, bounds.contains(CGPoint(x: x, y: y)) else {
            return .block("坐标 (\(x), \(y)) 超出屏幕范围 \(bounds)")
        }
        return .allow
    }

    /// 指针类动作按真实显示器逐块检查（避免多屏拼接产生的空洞被当作有效屏幕）。
    public func checkDisplayPoint(_ point: CGPoint, context: SafetyContext) -> SafetyDecision {
        checkDisplayBounds(x: Double(point.x), y: Double(point.y), context: context)
    }

    private func checkDisplayBounds(x: Double, y: Double, context: SafetyContext) -> SafetyDecision {
        guard x.isFinite, y.isFinite else {
            return .block("坐标 (\(x), \(y)) 非法")
        }
        let rects = context.displayBounds.isEmpty ? [context.screenBounds] : context.displayBounds
        let point = CGPoint(x: x, y: y)
        for rect in rects where rect.insetBy(dx: -2, dy: -2).contains(point) {
            return .allow
        }
        return .block("坐标 (\(x), \(y)) 不在任何有效屏幕范围内 \(rects)")
    }
}

/// 风险动作分类（保留用于自测/兼容；普通动作不再逐次弹确认）。
public enum RiskPolicy {
    public static func riskReason(for action: Action) -> String? {
        switch action {
        case .click, .doubleClick:
            return "点击/双击可能触发发送、删除、关闭等界面操作"
        case .rightClick:
            return "右键可能弹出菜单并触发后续操作"
        case .middleClick, .clickCount, .confirmAction, .clickAtCursor:
            return "点击/多次点击/确认点击可能触发界面操作"
        case .drag, .dragWithButton, .dragPath, .dragFromCursor:
            return "拖拽可能移动/删除文件或选择内容"
        case .type:
            return "文本输入可能触发发送、提交或修改内容"
        case .key:
            return "按键可能触发回车提交、删除、关闭或退出"
        case .hold:
            return "按住按键可能与后续操作组合成快捷键"
        case .holdMouse, .releaseMouse:
            return "按住/松开鼠标键可能与拖拽或选择组合"
        case .clipboardWrite, .clipboardClear:
            return "写入/清空剪贴板会覆盖用户当前剪贴板内容"
        case .focus:
            return "聚焦应用/窗口/菜单/工具栏可能切换当前前台界面"
        case .axPress, .axConfirm:
            return "按元素执行 AXPress/AXConfirm 可能触发按钮、菜单或提交操作"
        case .axSetValue:
            return "AX 写入文本可能触发提交或修改内容"
        case .axSelect, .axShowMenu, .axRaiseWindow:
            return "AX 选中/弹出菜单/抬起窗口可能改变界面状态"
        case .axFocus:
            return "AX 聚焦元素可能切换输入焦点"
        case .move, .moveRelative, .moveAxes, .scroll, .wait, .inspect, .release, .taskStopped, .done,
             .clipboardRead, .screenshotRegion, .drawArrow, .drawText, .clearAnnotations, .clearAnnotationsOn,
             .invertScreen, .drawArrowStyled, .drawTextStyled, .drawLine, .drawRect, .drawEllipse,
             .drawHighlight, .drawPath, .drawPlatter, .drawArc, .drawAngle, .drawInk,
             .canvasOperation, .taskActivate, .taskDismiss,
             .drawBadge, .spotlight, .dimScreen, .undoAnnotation, .redoAnnotation, .removeAnnotation,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink, .axQuery, .axActions:
            return nil
        }
    }

    public static func requiresConfirmation(_ action: Action) -> Bool {
        riskReason(for: action) != nil
    }
}

public enum ConfirmationResult: Equatable, Sendable {
    case allowOnce
    case cancel(String)
}

/// 同一执行器生命周期内的交互确认防循环状态（纯逻辑，可离线自测）。
/// - 用户取消/拒绝过的同一动作直接安全阻断，不循环重弹；
/// - 「允许一次」不写入永久允许列表，下一次同一动作仍需重新确认；
/// - 签名包含确认标题，Guardian 复核与 confirm 交互确认互不串用。
public struct ConfirmationRepeatGuard: Equatable, Sendable {
    private var deniedSignatures: Set<String>

    public init() {
        self.deniedSignatures = []
    }

    public static func signature(action: Action, title: String) -> String {
        "\(title)|\(action.summary)"
    }

    public func isDenied(action: Action, title: String) -> Bool {
        deniedSignatures.contains(Self.signature(action: action, title: title))
    }

    public mutating func recordDenied(action: Action, title: String) {
        deniedSignatures.insert(Self.signature(action: action, title: title))
    }

    public mutating func recordAllowed(action: Action, title: String) {
        deniedSignatures.remove(Self.signature(action: action, title: title))
    }

    public mutating func reset() {
        deniedSignatures.removeAll()
    }
}

public protocol ConfirmationProviding: AnyObject {
    /// 阻塞等待用户确认；只允许一次（Allow once）或取消/超时拒绝。
    func confirm(action: Action, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult
    /// 带自定义标题的确认（用于「Guardian 安全复核」面板）；默认回退到 confirm。
    func confirm(action: Action, title: String, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult
    /// 携带 commandID / streamSeq 的确认请求；协议扩展默认转发到旧签名，兼容现有提供方。
    func confirm(request: ConfirmationRequest) -> ConfirmationResult
    /// 取消当前等待中的确认面板；返回是否确实取消了 pending 确认。默认不支持（安全失败）。
    func cancelPendingConfirmation(reason: String) -> Bool
}

public extension ConfirmationProviding {
    func confirm(action: Action, title: String, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        confirm(action: action, reason: reason, timeoutSeconds: timeoutSeconds)
    }
    func confirm(request: ConfirmationRequest) -> ConfirmationResult {
        confirm(
            action: request.action,
            title: request.title,
            reason: request.reason,
            timeoutSeconds: request.timeoutSeconds
        )
    }
    func cancelPendingConfirmation(reason: String) -> Bool {
        false
    }
}

public enum ExecutionOutcome: Equatable, Sendable {
    case dryRun(String)
    case executed(String)
    case blocked(String)
    case stopped(String)
    case done(String)
    case failed(String)
}

public struct ExecutionRecord: Sendable {
    public let action: Action
    public let outcome: ExecutionOutcome

    public init(action: Action, outcome: ExecutionOutcome) {
        self.action = action
        self.outcome = outcome
    }
}

public struct ResolvedKey: Equatable, Sendable {
    public let keyCode: CGKeyCode
    public let flags: CGEventFlags

    public init(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// 可注入的键盘布局映射表（字符 → 虚拟键码 + Shift/Option 修饰）。
public struct KeyboardLayoutTable: Equatable, Sendable {
    public var identifier: String
    public var base: [Character: CGKeyCode]
    public var shifted: [Character: CGKeyCode]
    public var option: [Character: CGKeyCode]
    public var optionShifted: [Character: CGKeyCode]

    public init(
        identifier: String,
        base: [Character: CGKeyCode],
        shifted: [Character: CGKeyCode] = [:],
        option: [Character: CGKeyCode] = [:],
        optionShifted: [Character: CGKeyCode] = [:]
    ) {
        self.identifier = identifier
        self.base = base
        self.shifted = shifted
        self.option = option
        self.optionShifted = optionShifted
    }

    public func resolve(_ character: Character) -> ResolvedKey? {
        if let code = base[character] { return ResolvedKey(keyCode: code) }
        if let code = shifted[character] { return ResolvedKey(keyCode: code, flags: [.maskShift]) }
        if let code = option[character] { return ResolvedKey(keyCode: code, flags: [.maskAlternate]) }
        if let code = optionShifted[character] { return ResolvedKey(keyCode: code, flags: [.maskAlternate, .maskShift]) }
        return nil
    }

    /// 静态 US ANSI 表：既是可注入的离线测试布局，也是非拉丁/无布局数据时的回退表。
    public static let usANSI: KeyboardLayoutTable = {
        let base: [Character: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
            "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
            "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
            "n": 45, "m": 46, ".": 47, " ": 49, "`": 50
        ]
        var shifted: [Character: CGKeyCode] = [
            "!": 18, "@": 19, "#": 20, "$": 21, "%": 23, "^": 22, "&": 26, "*": 28,
            "(": 25, ")": 29, "_": 27, "+": 24, "{": 33, "}": 30, "|": 42, ":": 41,
            "\"": 39, "<": 43, ">": 47, "?": 44, "~": 50
        ]
        for (ch, code) in base where ch.isLetter {
            let upper = String(ch).uppercased()
            if upper.count == 1, let c = upper.first { shifted[c] = code }
        }
        let option: [Character: CGKeyCode] = [:]
        let optionShifted: [Character: CGKeyCode] = [:]
        return KeyboardLayoutTable(
            identifier: "com.apple.keylayout.US",
            base: base,
            shifted: shifted,
            option: option,
            optionShifted: optionShifted
        )
    }()
}

/// 按当前输入源布局解析字符 → 虚拟键码；ASCII-capable 优先，失败回退 US；
/// 每次解析检查输入源 identity，布局变化时自动重建缓存（不把启动时布局缓存死）。
public final class KeyboardLayoutMapper: @unchecked Sendable {
    public static let shared = KeyboardLayoutMapper(
        identityProvider: { KeyboardLayoutMapper.liveInputSourceIdentity() },
        tableLoader: { KeyboardLayoutMapper.liveLayoutTable() }
    )

    private let lock = NSLock()
    private let identityProvider: () -> String?
    private let tableLoader: () -> KeyboardLayoutTable?
    private var cachedTable: KeyboardLayoutTable?
    private var cachedIdentity: String?

    public init(table: KeyboardLayoutTable) {
        self.identityProvider = { table.identifier }
        self.tableLoader = { table }
        self.cachedTable = table
        self.cachedIdentity = table.identifier
    }

    public init(identityProvider: @escaping () -> String?, tableLoader: @escaping () -> KeyboardLayoutTable?) {
        self.identityProvider = identityProvider
        self.tableLoader = tableLoader
    }

    public convenience init() {
        self.init(
            identityProvider: { KeyboardLayoutMapper.liveInputSourceIdentity() },
            tableLoader: { KeyboardLayoutMapper.liveLayoutTable() }
        )
    }

    public var currentIdentifier: String {
        currentTable().identifier
    }

    public func refresh() {
        lock.lock()
        cachedTable = nil
        cachedIdentity = nil
        lock.unlock()
        _ = currentTable()
    }

    private func currentTable() -> KeyboardLayoutTable {
        // 不在持锁期间调用 provider：默认 provider 会同步切到主线程读取 TIS，
        // 若主线程此时也进入 currentTable 等锁，会造成死锁。
        let identity = identityProvider()
        lock.lock()
        if let identity, identity == cachedIdentity, let cached = cachedTable {
            lock.unlock()
            return cached
        }
        lock.unlock()
        if let loaded = tableLoader() {
            lock.lock()
            cachedTable = loaded
            cachedIdentity = identity ?? loaded.identifier
            lock.unlock()
            return loaded
        }
        lock.lock()
        cachedTable = nil
        cachedIdentity = nil
        lock.unlock()
        return .usANSI
    }

    public func resolve(_ character: Character) -> ResolvedKey? {
        let table = currentTable()
        if let resolved = table.resolve(character) { return resolved }
        // 中文等非拉丁输入源/布局缺失时回退到 US 表。
        if table.identifier != KeyboardLayoutTable.usANSI.identifier,
           let fallback = KeyboardLayoutTable.usANSI.resolve(character) {
            return fallback
        }
        return nil
    }

    // MARK: - Live TIS/UCKeyTranslate

    /// HIToolbox 的 TIS/TSM 接口要求主线程（内部 dispatch_assert_queue），
    /// 任务执行在后台 Task.detached 中，必须同步切回主线程再读取输入源。
    private static func onMain<T>(_ body: () -> T) -> T {
        if Thread.isMainThread { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    private static func liveInputSource() -> TISInputSource? {
        onMain {
            if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
                return source
            }
            if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() {
                return source
            }
            return nil
        }
    }

    private static func liveInputSourceIdentity() -> String? {
        onMain {
            guard let source = liveInputSource() else { return nil }
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
            let cf = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue()
            return cf as String
        }
    }

    private static func liveLayoutTable() -> KeyboardLayoutTable? {
        onMain {
            liveLayoutTableOnMain()
        }
    }

    private static func liveLayoutTableOnMain() -> KeyboardLayoutTable? {
        guard let source = liveInputSource(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = unsafeBitCast(raw, to: CFData.self) as Data
        guard !data.isEmpty else { return nil }
        let identifier: String = {
            if let idRaw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                return (Unmanaged<CFString>.fromOpaque(idRaw).takeUnretainedValue() as String)
            }
            return "live.asc"
        }()
        var base: [Character: CGKeyCode] = [:]
        var shifted: [Character: CGKeyCode] = [:]
        var option: [Character: CGKeyCode] = [:]
        var optionShifted: [Character: CGKeyCode] = [:]
        let kbdType = UInt32(LMGetKbdType())
        data.withUnsafeBytes { rawBuffer in
            guard let layoutPtr = rawBuffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            func translate(_ keyCode: UInt16, _ modifiers: UInt32) -> String? {
                var deadKeyState: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 8)
                var length = 0
                let status = UCKeyTranslate(
                    layoutPtr,
                    keyCode,
                    UInt16(kUCKeyActionDown),
                    modifiers,
                    kbdType,
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    chars.count,
                    &length,
                    &chars
                )
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: chars, count: length)
            }
            let shiftMod = UInt32(shiftKey >> 8)
            let optionMod = UInt32(optionKey >> 8)
            for code in UInt16(0)...UInt16(127) {
                let keyCode = CGKeyCode(code)
                if let s = translate(code, 0), s.count == 1, let ch = s.first, !ch.isNewline {
                    if base[ch] == nil { base[ch] = keyCode }
                }
                if let s = translate(code, shiftMod), s.count == 1, let ch = s.first, !ch.isNewline {
                    if shifted[ch] == nil { shifted[ch] = keyCode }
                }
                if let s = translate(code, optionMod), s.count == 1, let ch = s.first, !ch.isNewline {
                    if option[ch] == nil { option[ch] = keyCode }
                }
                if let s = translate(code, optionMod | shiftMod), s.count == 1, let ch = s.first, !ch.isNewline {
                    if optionShifted[ch] == nil { optionShifted[ch] = keyCode }
                }
            }
        }
        guard !base.isEmpty || !shifted.isEmpty else { return nil }
        return KeyboardLayoutTable(
            identifier: identifier,
            base: base,
            shifted: shifted,
            option: option,
            optionShifted: optionShifted
        )
    }
}

public enum KeyMap {
    public static func resolve(
        _ rawName: String,
        layout: KeyboardLayoutMapper = KeyboardLayoutMapper.shared
    ) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        var normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { !$0.isWhitespace }
        guard !normalized.isEmpty else { return nil }
        // `cmd++` / `cmd+shift++` 这类末尾双加号表示字面量加号键；先归一为 plus，避免 split 出空 token。
        if normalized == "+" {
            normalized = "plus"
        } else if normalized.hasSuffix("++") {
            while normalized.hasSuffix("+") { normalized.removeLast() }
            normalized = normalized.isEmpty ? "plus" : normalized + "+plus"
        }
        let tokens = normalized
            .split(separator: "+", omittingEmptySubsequences: false)
            .map(String.init)
        guard !tokens.isEmpty, tokens.allSatisfy({ !$0.isEmpty }), let last = tokens.last else { return nil }
        var flags: CGEventFlags = []
        for modifier in tokens.dropLast() {
            switch modifier {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: return nil
            }
        }
        if let code = namedKeyCode(for: last) {
            return (code, flags)
        }
        switch last {
        case "cmd", "command": return (55, flags.union(.maskCommand))
        case "shift": return (56, flags.union(.maskShift))
        case "opt", "option", "alt": return (58, flags.union(.maskAlternate))
        case "ctrl", "control": return (59, flags.union(.maskControl))
        case "fn", "function": return (63, flags.union(.maskSecondaryFn))
        case "capslock", "caps_lock": return (57, flags.union(.maskAlphaShift))
        default: break
        }
        // 符号名别名：先按当前布局解析基础键位，再叠加符号自身需要的 Shift（与用户显式 Shift 用 union 去重）。
        if let alias = symbolAliases[last], let resolved = layout.resolve(alias.character) {
            return (resolved.keyCode, flags.union(resolved.flags).union(alias.flags))
        }
        // 字母/符号按当前布局解析；布局表缺失时由 mapper 回退 US。
        if last.count == 1, let character = last.first, let resolved = layout.resolve(character) {
            return (resolved.keyCode, flags.union(resolved.flags))
        }
        return nil
    }

    private static let symbolAliases: [String: (character: Character, flags: CGEventFlags)] = [
        "plus": ("=", [.maskShift]),
        "minus": ("-", []),
        "equal": ("=", []), "equals": ("=", []),
        "comma": (",", []),
        "period": (".", []), "dot": (".", []),
        "slash": ("/", []),
        "backslash": ("\\", []),
        "semicolon": (";", []),
        "quote": ("'", []), "apostrophe": ("'", []),
        "bracketleft": ("[", []), "leftbracket": ("[", []), "lbracket": ("[", []),
        "bracketright": ("]", []), "rightbracket": ("]", []), "rbracket": ("]", []),
        "grave": ("`", []), "backquote": ("`", []), "backtick": ("`", []),
        "underscore": ("-", [.maskShift]),
        "colon": (";", [.maskShift]),
        "question": ("/", [.maskShift]), "questionmark": ("/", [.maskShift]),
        "exclamation": ("1", [.maskShift]), "exclamationmark": ("1", [.maskShift]),
        "at": ("2", [.maskShift]),
        "dollar": ("4", [.maskShift]),
        "percent": ("5", [.maskShift]),
        "ampersand": ("7", [.maskShift]),
        "asterisk": ("8", [.maskShift]),
        "parenleft": ("9", [.maskShift]), "leftparen": ("9", [.maskShift]),
        "parenright": ("0", [.maskShift]), "rightparen": ("0", [.maskShift]),
        "braceleft": ("[", [.maskShift]), "leftbrace": ("[", [.maskShift]),
        "braceright": ("]", [.maskShift]), "rightbrace": ("]", [.maskShift]),
        "bar": ("\\", [.maskShift]), "pipe": ("\\", [.maskShift]),
        "tilde": ("`", [.maskShift]),
        "less": (",", [.maskShift]), "greater": (".", [.maskShift])
    ]

    private static let nameMap: [String: CGKeyCode] = [
        "return": 36, "enter": 36,
        "tab": 48,
        "space": 49, "spacebar": 49,
        "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53,
        "forwarddelete": 117, "del": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111
    ]

    private static func namedKeyCode(for key: String) -> CGKeyCode? {
        nameMap[key]
    }
}

/// 文本输入分段：控制字符映射为键事件，其余按 Unicode 字素簇（Character）聚合，
/// 每段不超过 CGEventKeyboardSetUnicodeString 的 20 UTF-16 单元，且绝不拆开一个字素簇。
public struct TextInputSegment: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case unicode(String)
        case key(CGKeyCode)
    }

    public let kind: Kind

    public init(kind: Kind) {
        self.kind = kind
    }
}

public enum TextInputPlanner {
    public static let maxUTF16PerEvent = 20
    public static let maxGraphemes = 4000

    public static func segments(for text: String, maxUTF16PerEvent: Int = maxUTF16PerEvent) -> [TextInputSegment] {
        let limit = max(1, min(20, maxUTF16PerEvent))
        var result: [TextInputSegment] = []
        var current = ""
        var currentUnits = 0
        var graphemeCount = 0

        func flush() {
            if !current.isEmpty {
                result.append(TextInputSegment(kind: .unicode(current)))
                current = ""
                currentUnits = 0
            }
        }

        for character in text {
            if graphemeCount >= maxGraphemes { break }
            graphemeCount += 1
            switch character {
            case "\n", "\r", "\r\n":
                flush()
                result.append(TextInputSegment(kind: .key(36))) // Return
            case "\t":
                flush()
                result.append(TextInputSegment(kind: .key(48))) // Tab
            default:
                let units = String(character).utf16.count
                if currentUnits > 0 && currentUnits + units > limit {
                    flush()
                }
                current.append(character)
                currentUnits += units
                // 单个字素簇超过 20 单元（极长组合序列）时仍保持为一个完整字素簇，不拆开。
                if currentUnits >= limit {
                    flush()
                }
            }
        }
        flush()
        return result
    }
}

/// 执行器配置，由 SkydiveRESettings 映射并做值域约束。
public struct InputExecutionConfig: Equatable, Sendable {
    public var textEventDelayMs: Double
    public var clickQuietPeriodMs: Int
    public var pointerQuietPeriodMs: Int
    public var keyboardQuietPeriodMs: Int
    public var postKeyboardToTargetProcess: Bool
    public var quietPeriodMaxWaitMs: Int
    /// 本地前置安全复核（默认开）；由设置映射。
    public var autoSafetyReviewEnabled: Bool
    public var safetyReviewStrictness: SafetyReviewStrictness

    public init(
        textEventDelayMs: Double = 0.25,
        clickQuietPeriodMs: Int = 150,
        pointerQuietPeriodMs: Int = 50,
        keyboardQuietPeriodMs: Int = 50,
        postKeyboardToTargetProcess: Bool = true,
        quietPeriodMaxWaitMs: Int = 2000,
        autoSafetyReviewEnabled: Bool = true,
        safetyReviewStrictness: SafetyReviewStrictness = .standard
    ) {
        let delay = textEventDelayMs.isFinite ? textEventDelayMs : 0.25
        self.textEventDelayMs = max(SkydiveRESettings.textEventDelayMsRange.lowerBound, min(SkydiveRESettings.textEventDelayMsRange.upperBound, delay))
        self.clickQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, clickQuietPeriodMs))
        self.pointerQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, pointerQuietPeriodMs))
        self.keyboardQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, keyboardQuietPeriodMs))
        self.postKeyboardToTargetProcess = postKeyboardToTargetProcess
        self.quietPeriodMaxWaitMs = max(0, min(5000, quietPeriodMaxWaitMs))
        self.autoSafetyReviewEnabled = autoSafetyReviewEnabled
        self.safetyReviewStrictness = safetyReviewStrictness
    }

    public init(settings: SkydiveRESettings) {
        self.init(
            textEventDelayMs: settings.textEventDelayMs,
            clickQuietPeriodMs: settings.clickQuietPeriodMs,
            pointerQuietPeriodMs: settings.pointerQuietPeriodMs,
            keyboardQuietPeriodMs: settings.keyboardQuietPeriodMs,
            postKeyboardToTargetProcess: settings.postKeyboardToTargetProcess,
            quietPeriodMaxWaitMs: 2000,
            autoSafetyReviewEnabled: settings.autoSafetyReviewEnabled,
            safetyReviewStrictness: settings.safetyReviewStrictness
        )
    }
}

public enum EventDeliveryTarget: Equatable, Sendable {
    case global
    case process(Int32)
}

public protocol EventDelivering: AnyObject {
    func deliver(_ event: CGEvent, to target: EventDeliveryTarget)
}

public final class CGEventDeliverer: EventDelivering {
    public init() {}

    public func deliver(_ event: CGEvent, to target: EventDeliveryTarget) {
        // 统一给本 App 注入事件打标记，并登记一段注入活动窗口，供物理输入监听/热键轮询过滤。
        SyntheticEventMarker.tag(event)
        SyntheticInputActivity.shared.begin()
        defer { SyntheticInputActivity.shared.end() }
        switch target {
        case .process(let pid):
            event.postToPid(pid)
        case .global:
            event.post(tap: .cghidEventTap)
        }
    }
}

public struct EventDeliveryDecision: Equatable, Sendable {
    public let target: EventDeliveryTarget
    public let note: String
}

public enum EventDeliveryPolicy {
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    public static func decide(
        configured: Bool,
        targetPID: Int32?,
        ownPID: Int32,
        targetAlive: Bool,
        targetIsForeground: Bool = false
    ) -> EventDeliveryDecision {
        guard configured else {
            return EventDeliveryDecision(target: .global, note: "global(target-delivery-disabled)")
        }
        guard let pid = targetPID else {
            return EventDeliveryDecision(target: .global, note: "global(no-frontmost-pid)")
        }
        guard pid > 0 else {
            return EventDeliveryDecision(target: .global, note: "global(invalid-pid)")
        }
        guard pid != ownPID else {
            return EventDeliveryDecision(target: .global, note: "global(self-pid)")
        }
        guard targetAlive else {
            return EventDeliveryDecision(target: .global, note: "global(target-pid-dead)")
        }
        // 目标已确认是前台应用时，键盘/文本走全局 HID 事件。
        // Chromium/Chrome、Safari 等浏览器会丢弃 CGEventPostToPid 键盘事件；全局 HID 在目标真正
        // 前台聚焦后投递最可靠，且事件带 SyntheticEventMarker，不会被物理输入监听误判为人工接管。
        if targetIsForeground {
            return EventDeliveryDecision(target: .global, note: "global(hid-foreground:\(pid))")
        }
        // 仅在目标未能确认前台聚焦时保留旧的定向投递兼容路径（不会误把全局事件送给 Skydive 自身）。
        return EventDeliveryDecision(target: .process(pid), note: "postToPid(\(pid)) focus-unconfirmed")
    }
}

/// 键盘目标选择结果（纯逻辑，可离线自测）。
public struct KeyboardTargetSelection: Equatable, Sendable {
    public let pid: Int32?
    public let source: String

    public init(pid: Int32?, source: String) {
        self.pid = pid
        self.source = source
    }
}

/// 键盘输入目标解析：
/// 1) 当前前台是非 Skydive 的外部应用 -> 直接用前台应用；
/// 2) 当前前台是 Skydive 自身（keepFocusInSkydive / 刚启动任务）-> 用最近一次点击命中的外部进程；
/// 3) 否则用最近一次非 Skydive 前台应用（任务开始前或窗口切换前记录）。
/// 任何情况下都不会把 Skydive 自身作为键盘目标。
public enum KeyboardTargetResolver {
    public static func select(
        frontmostPID: Int32?,
        ownPID: Int32,
        lastClickedPID: Int32?,
        lastExternalPID: Int32?,
        isAlive: (Int32) -> Bool
    ) -> KeyboardTargetSelection {
        func valid(_ pid: Int32?) -> Int32? {
            guard let pid, pid > 0, pid != ownPID, isAlive(pid) else { return nil }
            return pid
        }
        if let pid = valid(frontmostPID) {
            return KeyboardTargetSelection(pid: pid, source: "frontmost")
        }
        if let pid = valid(lastClickedPID) {
            return KeyboardTargetSelection(pid: pid, source: "last-click")
        }
        if let pid = valid(lastExternalPID) {
            return KeyboardTargetSelection(pid: pid, source: "last-external")
        }
        return KeyboardTargetSelection(pid: nil, source: "none")
    }
}

/// 屏幕点命中的窗口归属（纯逻辑，可离线自测）。
public struct WindowTargetInfo: Equatable, Sendable {
    public let ownerPID: Int32
    public let layer: Int
    public let bounds: CGRect

    public init(ownerPID: Int32, layer: Int, bounds: CGRect) {
        self.ownerPID = ownerPID
        self.layer = layer
        self.bounds = bounds
    }
}

public enum WindowTargetResolver {
    /// windows 按从前到后排列；上层是 Skydive 自身窗口时直接返回 nil（避免穿透到下层误选），
    /// 否则返回最上层普通应用窗口（layer == 0）的 PID。
    public static func ownerPID(
        at point: CGPoint,
        windows: [WindowTargetInfo],
        excluding excludedPID: Int32
    ) -> Int32? {
        for window in windows {
            guard window.bounds.width > 1, window.bounds.height > 1, window.bounds.contains(point) else { continue }
            if window.ownerPID == excludedPID { return nil }
            guard window.layer == 0, window.ownerPID > 0 else { continue }
            return window.ownerPID
        }
        return nil
    }

    public static func ownerPID(at point: CGPoint, excluding excludedPID: Int32) -> Int32? {
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            var infos: [WindowTargetInfo] = []
            for info in rawList {
                guard let owner = info[kCGWindowOwnerPID as String] as? Int,
                      let layer = info[kCGWindowLayer as String] as? Int,
                      let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
                infos.append(WindowTargetInfo(ownerPID: Int32(owner), layer: layer, bounds: bounds))
            }
            return ownerPID(at: point, windows: infos, excluding: excludedPID)
        }
        // CGWindowList 不可用时再用 AX 位置命中兜底（未授权时静默跳过）。
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, Int32(pid) != excludedPID else { return nil }
        return Int32(pid)
    }
}

/// 最近一次非 Skydive 的活跃应用/点击目标跟踪。用于 keepFocusInSkydive 或任务刚启动时
/// 当前前台是 Skydive 自身的情况下，仍能找到用户正在操作的外部应用。
public final class ExternalApplicationTracker: @unchecked Sendable {
    public static let shared = ExternalApplicationTracker()
    private let lock = NSLock()
    private let ownPID: Int32
    private var lastExternalPID: Int32?
    private var observer: NSObjectProtocol?

    public init(ownPID: Int32 = getpid(), startObserving: Bool = true) {
        self.ownPID = ownPID
        guard startObserving else { return }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           front != ownPID, front > 0 {
            self.lastExternalPID = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.record(app.processIdentifier)
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    public func record(_ pid: Int32?) {
        guard let pid, pid > 0, pid != ownPID else { return }
        lock.lock()
        lastExternalPID = pid
        lock.unlock()
    }

    public func lastPID() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return lastExternalPID
    }
}

/// 应用前台激活 + 窗口抬起（NSRunningApplication.activate + AX raise）。
public enum ApplicationFocus {
    @discardableResult
    public static func activate(pid: Int32) -> Bool {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            if #available(macOS 14.0, *) {
                _ = app.activate(options: [.activateAllWindows])
            } else {
                _ = app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
            }
        }
        raiseWindow(pid: pid)
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    public static func raiseWindow(pid: Int32) {
        guard pid > 0 else { return }
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var windowValue: CFTypeRef?
        var status = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowValue)
        if status != .success || windowValue == nil {
            status = AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &windowValue)
        }
        guard status == .success, let windowValue else { return }
        let window = unsafeBitCast(windowValue, to: AXUIElement.self)
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
}

public enum FrontmostProcess {
    public static func currentPID() -> Int32? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
}

/// 输入执行阶段的安全生命周期事件（供 OverlayUI 映射到官方 safetyStarted/safetyFinished 与审计）。
public struct InputSafetyLifecycleEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case safetyGate
        case guardianApproval
        case interactiveConfirmation
    }

    public enum Phase: String, Sendable {
        case started
        case finished
    }

    public var checkID: String
    public var kind: Kind
    public var phase: Phase
    public var actionSummary: String
    public var outcome: OfficialSafetyOutcome?
    public var explanation: String?

    public init(
        checkID: String,
        kind: Kind,
        phase: Phase,
        actionSummary: String,
        outcome: OfficialSafetyOutcome? = nil,
        explanation: String? = nil
    ) {
        self.checkID = checkID
        self.kind = kind
        self.phase = phase
        self.actionSummary = actionSummary
        self.outcome = outcome
        self.explanation = explanation
    }
}

/// 读取当前系统真实按下的修饰键（CGEventSource 状态），不伪造；离线测试可注入 flag 值。
public enum HeldModifierSnapshot {
    public static func modifierNames(from flags: CGEventFlags) -> [String] {
        var names: [String] = []
        if flags.contains(.maskCommand) { names.append("cmd") }
        if flags.contains(.maskShift) { names.append("shift") }
        if flags.contains(.maskAlternate) { names.append("opt") }
        if flags.contains(.maskControl) { names.append("ctrl") }
        if flags.contains(.maskSecondaryFn) { names.append("fn") }
        if flags.contains(.maskAlphaShift) { names.append("capslock") }
        return names
    }

    public static func currentSystemModifiers() -> [String] {
        modifierNames(from: CGEventSource.flagsState(.combinedSessionState))
    }

    public static func normalizeModifierName(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "cmd", "command", "⌘", "meta", "super": return "cmd"
        case "shift", "⇧": return "shift"
        case "opt", "option", "alt", "⌥": return "opt"
        case "ctrl", "control", "⌃": return "ctrl"
        case "fn", "function", "globe": return "fn"
        case "capslock", "caps_lock", "caps": return "capslock"
        default: return nil
        }
    }
}

/// 执行器可注入环境（离线自测使用 fake deliverer/clock，不向真实屏幕注入事件）。
public struct InputExecutorEnvironment {
    public var safetyContextProvider: () -> SafetyContext
    public var postEventAccessProvider: () -> Bool
    public var targetPIDProvider: () -> Int32?
    public var processAliveProvider: (Int32) -> Bool
    public var lastPhysicalInputProvider: () -> TimeInterval?
    public var nowProvider: () -> TimeInterval
    public var sleepMicroseconds: (UInt32) -> Void
    public var deliverer: EventDelivering
    public var ownPID: Int32
    public var cancelProvider: () -> Bool
    public var pointerLocationProvider: () -> CGPoint
    /// 可选审计日志回调（安全复核事件：Checking this action for safety / blocked by auto-review）。
    public var auditLog: (String) -> Void
    /// 可选安全生命周期观察者（安全门/复核/确认门 started/finished）。
    public var safetyLifecycleObserver: ((InputSafetyLifecycleEvent) -> Void)?
    /// 最近一次非 Skydive 前台应用 PID（用于当前前台是自身时找回外部目标）。
    public var lastExternalTargetPIDProvider: () -> Int32?
    /// 屏幕点命中窗口的进程 PID 解析（点击后记录外部目标；默认关闭，由 OverlayUI/CLI 注入真实解析）。
    public var targetPIDAtPointProvider: (CGPoint) -> Int32?
    /// 将目标应用激活到前台并抬起窗口（离线测试注入 fake，不触碰真实界面）。
    public var applicationActivator: (Int32) -> Bool
    /// 观察到外部目标 PID 时回调（用于更新应用级跟踪器）。
    public var externalTargetObserver: (Int32) -> Void
    /// 激活后确认前台 PID 的轮询次数与间隔。
    public var focusConfirmationPollAttempts: Int
    public var focusConfirmationPollIntervalMicroseconds: UInt32
    /// 当前帧所属显示器世代/显示器 ID（s3 帧新鲜度校验用；s2 仅建接口，默认 nil）。
    public var captureIdentityProvider: (() -> CaptureIdentity?)?
    /// 是否强制要求执行上下文携带帧令牌（生产 s3 打开；s2 默认关闭）。
    public var requiresFreshFrameToken: Bool

    public init(
        safetyContextProvider: @escaping () -> SafetyContext = { SafetyContext.live() },
        postEventAccessProvider: @escaping () -> Bool = { CGPreflightPostEventAccess() },
        targetPIDProvider: @escaping () -> Int32? = { FrontmostProcess.currentPID() },
        processAliveProvider: @escaping (Int32) -> Bool = { EventDeliveryPolicy.isProcessAlive($0) },
        lastPhysicalInputProvider: @escaping () -> TimeInterval? = { nil },
        nowProvider: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
        sleepMicroseconds: @escaping (UInt32) -> Void = { usleep($0) },
        deliverer: EventDelivering = CGEventDeliverer(),
        ownPID: Int32 = getpid(),
        cancelProvider: @escaping () -> Bool = { false },
        pointerLocationProvider: @escaping () -> CGPoint = { ScreenCaptureService.pointerLocation() },
        auditLog: @escaping (String) -> Void = { _ in },
        safetyLifecycleObserver: ((InputSafetyLifecycleEvent) -> Void)? = nil,
        lastExternalTargetPIDProvider: @escaping () -> Int32? = { nil },
        targetPIDAtPointProvider: @escaping (CGPoint) -> Int32? = { _ in nil },
        applicationActivator: @escaping (Int32) -> Bool = { ApplicationFocus.activate(pid: $0) },
        externalTargetObserver: @escaping (Int32) -> Void = { _ in },
        focusConfirmationPollAttempts: Int = 8,
        focusConfirmationPollIntervalMicroseconds: UInt32 = 25_000,
        captureIdentityProvider: (() -> CaptureIdentity?)? = nil,
        requiresFreshFrameToken: Bool = false
    ) {
        self.safetyContextProvider = safetyContextProvider
        self.postEventAccessProvider = postEventAccessProvider
        self.targetPIDProvider = targetPIDProvider
        self.processAliveProvider = processAliveProvider
        self.lastPhysicalInputProvider = lastPhysicalInputProvider
        self.nowProvider = nowProvider
        self.sleepMicroseconds = sleepMicroseconds
        self.deliverer = deliverer
        self.ownPID = ownPID
        self.cancelProvider = cancelProvider
        self.pointerLocationProvider = pointerLocationProvider
        self.auditLog = auditLog
        self.safetyLifecycleObserver = safetyLifecycleObserver
        self.lastExternalTargetPIDProvider = lastExternalTargetPIDProvider
        self.targetPIDAtPointProvider = targetPIDAtPointProvider
        self.applicationActivator = applicationActivator
        self.externalTargetObserver = externalTargetObserver
        self.focusConfirmationPollAttempts = max(0, focusConfirmationPollAttempts)
        self.focusConfirmationPollIntervalMicroseconds = focusConfirmationPollIntervalMicroseconds
        self.captureIdentityProvider = captureIdentityProvider
        self.requiresFreshFrameToken = requiresFreshFrameToken
    }
}

public struct QuietPeriodGateResult: Equatable, Sendable {
    public let waitedMs: Int
    public let timedOut: Bool
    public let cancelled: Bool

    public init(waitedMs: Int, timedOut: Bool, cancelled: Bool) {
        self.waitedMs = waitedMs
        self.timedOut = timedOut
        self.cancelled = cancelled
    }
}

/// 在执行 click/key/type/scroll 前等待物理输入静止（使用 PhysicalInputMonitor 记录的最后物理输入时间）。
public struct PhysicalInputQuietGate: Equatable, Sendable {
    public var clickQuietPeriodMs: Int
    public var pointerQuietPeriodMs: Int
    public var keyboardQuietPeriodMs: Int
    public var maxWaitMs: Int

    public init(config: InputExecutionConfig) {
        self.clickQuietPeriodMs = config.clickQuietPeriodMs
        self.pointerQuietPeriodMs = config.pointerQuietPeriodMs
        self.keyboardQuietPeriodMs = config.keyboardQuietPeriodMs
        self.maxWaitMs = max(0, min(5000, config.quietPeriodMaxWaitMs))
    }

    public init(clickQuietPeriodMs: Int, pointerQuietPeriodMs: Int, keyboardQuietPeriodMs: Int, maxWaitMs: Int = 2000) {
        self.clickQuietPeriodMs = max(0, min(5000, clickQuietPeriodMs))
        self.pointerQuietPeriodMs = max(0, min(5000, pointerQuietPeriodMs))
        self.keyboardQuietPeriodMs = max(0, min(5000, keyboardQuietPeriodMs))
        self.maxWaitMs = max(0, min(5000, maxWaitMs))
    }

    public static func category(for action: Action) -> String? {
        switch action {
        case .click, .doubleClick, .rightClick, .middleClick, .clickCount, .clickAtCursor,
             .confirmAction, .drag, .dragWithButton, .dragPath, .dragFromCursor, .holdMouse,
             .axPress, .axConfirm, .axSelect, .axShowMenu, .axRaiseWindow:
            return "click"
        case .move, .moveRelative, .moveAxes, .scroll:
            return "pointer"
        case .type, .key, .hold, .axSetValue:
            return "keyboard"
        case .focus(let target, _):
            return FocusService.normalize(target) == "next_control" ? "keyboard" : nil
        case .axFocus:
            return "keyboard"
        default:
            return nil
        }
    }

    public func requiredQuietMs(for action: Action) -> Int {
        switch PhysicalInputQuietGate.category(for: action) {
        case "click": return clickQuietPeriodMs
        case "pointer": return pointerQuietPeriodMs
        case "keyboard": return keyboardQuietPeriodMs
        default: return 0
        }
    }

    public func wait(
        for action: Action,
        lastPhysicalInput: () -> TimeInterval?,
        now: () -> TimeInterval,
        sleepMicroseconds: (UInt32) -> Void,
        shouldCancel: () -> Bool
    ) -> QuietPeriodGateResult {
        let required = requiredQuietMs(for: action)
        guard required > 0 else {
            return QuietPeriodGateResult(waitedMs: 0, timedOut: false, cancelled: false)
        }
        let limitMs = min(5000, max(required, maxWaitMs))
        let start = now()
        while true {
            if shouldCancel() {
                let waited = Int(((now() - start) * 1000).rounded())
                return QuietPeriodGateResult(waitedMs: max(0, waited), timedOut: false, cancelled: true)
            }
            let current = now()
            guard let last = lastPhysicalInput() else {
                let waited = Int(((current - start) * 1000).rounded())
                return QuietPeriodGateResult(waitedMs: max(0, waited), timedOut: false, cancelled: false)
            }
            let idleMs = (current - last) * 1000
            if idleMs >= Double(required) {
                let waited = Int(((current - start) * 1000).rounded())
                return QuietPeriodGateResult(waitedMs: max(0, waited), timedOut: false, cancelled: false)
            }
            let elapsedMs = (current - start) * 1000
            if elapsedMs >= Double(limitMs) {
                let waited = Int(elapsedMs.rounded())
                return QuietPeriodGateResult(waitedMs: max(0, waited), timedOut: true, cancelled: false)
            }
            let needForIdle = Double(required) - idleMs
            let needForLimit = Double(limitMs) - elapsedMs
            let stepMs = max(1.0, min(10.0, min(needForIdle, needForLimit)))
            sleepMicroseconds(UInt32(stepMs * 1000.0))
        }
    }
}

public enum SystemInspector {
    public static func inspect(
        query: String?,
        context: SafetyContext = .live(),
        accessibilityService: AccessibilityService = .shared
    ) -> String {
        var parts: [String] = []
        parts.append("frontmost=\(context.frontmostName ?? "unknown") [\(context.frontmostBundleID ?? "unknown")]")
        parts.append("screenBounds=\(Int(context.screenBounds.width))x\(Int(context.screenBounds.height))@(\(Int(context.screenBounds.minX)),\(Int(context.screenBounds.minY)))")
        parts.append("secureInput=\(context.secureInput)")
        parts.append("focusedSecureTextField=\(context.focusedIsSecureTextField)")
        let screens = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ",")
        if !screens.isEmpty {
            parts.append("screens=\(screens)")
        }
        let displays = ScreenCaptureService.onlineDisplays()
        if !displays.isEmpty {
            parts.append("displays=" + displays.map { ScreenshotContext.summary($0) }.joined(separator: " | "))
        }
        let pointer = ScreenCaptureService.pointerLocation()
        let cursorDisplayID = DisplaySelector.displayID(containing: pointer, in: displays)
        parts.append("cursor=(\(ScreenshotContext.fmt(pointer.x)),\(ScreenshotContext.fmt(pointer.y)))@display=\(cursorDisplayID.map(String.init) ?? "none")")
        if let selected = ScreenCaptureService.resolveDisplay() {
            parts.append("selectedDisplay=\(ScreenshotContext.summary(selected))")
        }
        parts.append("confirmTimeout=\(ConfirmationRequest.defaultTimeoutNumberText)s")
        // 复用 AX 上下文摘要（最多 600 字符）；权限不足/失败给出可读失败文本，不阻塞 inspect。
        let ax = accessibilityService.contextPayload(maxChars: 600)
        if let error = ax.error, !error.isEmpty {
            let singleLine = error
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append("axError=\(singleLine)")
        } else if let payload = ax.payload, !payload.text.isEmpty {
            parts.append("axContext:\n\(payload.text)")
        } else {
            parts.append("axError=无法读取辅助功能界面摘要")
        }
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("query=\(query)")
        }
        return parts.joined(separator: "; ")
    }
}

/// 最小动作执行器：CGEventPost 注入鼠标/键盘；--dry-run 只检查与打印，不注入。
public final class InputExecutor {
    public static let defaultConfirmationTimeout: TimeInterval = ConfirmationRequest.defaultTimeoutSeconds

    public var dryRun: Bool
    public var safetyGate: SafetyGate
    public var mapper: CoordinateMapper
    public var confirmationProvider: ConfirmationProviding?
    public var confirmationTimeout: TimeInterval
    public var safetyReviewer: ActionSafetyReviewer
    public var config: InputExecutionConfig
    public var keyboardLayout: KeyboardLayoutMapper
    public let eventSource: CGEventSource?
    private let environment: InputExecutorEnvironment
    /// 可选笔记动作处理器（note_list/read/write/append/link）；为 nil 时返回失败说明。
    public var notesHandler: NotesActionHandling?
    /// 可选本地任务队列处理器（activate/dismiss）；由 OverlayUI 接入真实队列，离线测试可注入 fake。
    public var taskQueueHandler: TaskQueueActionHandling?
    /// 桌面批注动作处理器（默认共享覆盖层；离线自测注入 fake，避免创建窗口）。
    public var annotationHandler: AnnotationActionHandling
    /// AX 服务（默认使用系统 AXBackend；离线自测可注入 fake backend）。
    public var accessibilityService: AccessibilityService
    private let heldRegistry = HeldInputRegistry()
    private let eventLock = NSRecursiveLock()
    private var confirmationRepeatGuard = ConfirmationRepeatGuard()
    private var lastClickedTargetPID: Int32?
    private var lastExternalTargetPID: Int32?

    /// 清空当前执行器内的“已拒绝动作”记忆（用于显式重新开始一次安全确认流程/测试）。
    public func resetConfirmationGuard() {
        confirmationRepeatGuard.reset()
    }

    /// 任务结束/取消时重置任务级安全状态（安全复核累积文本/修饰键 + 确认拒绝记忆）；键鼠释放由 releaseAllHeldInputs 负责。
    public func resetTaskState() {
        confirmationRepeatGuard.reset()
        safetyReviewer.reset()
    }

    /// 当前保持/瞬态按下的键鼠快照（供自测与 e2e 观察）。
    public func heldInputSnapshot() -> HeldInputSnapshot {
        heldRegistry.snapshot()
    }

    /// 确认放行后重新采集安全上下文：重跑 SafetyGate，并对坐标类动作再做一次有效显示器边界检查。
    private func recheckSafetyAfterApproval(action: Action, mapped: Action, index: Int, total: Int) -> String? {
        let fresh = environment.safetyContextProvider()
        let pointer = environment.pointerLocationProvider()
        if case .block(let reason) = safetyGate.evaluate(
            action: mapped,
            index: index,
            total: total,
            context: fresh,
            pointerLocation: pointer
        ) {
            return reason
        }
        func checkPoint(_ x: Double, _ y: Double) -> String? {
            if case .block(let reason) = safetyGate.checkDisplayPoint(CGPoint(x: x, y: y), context: fresh) {
                return reason
            }
            return nil
        }
        switch mapped {
        case .click(let x, let y), .doubleClick(let x, let y), .rightClick(let x, let y),
             .middleClick(let x, let y), .clickCount(let x, let y, _, _, _),
             .confirmAction(let x, let y, _), .move(let x, let y):
            return checkPoint(x, y)
        case .drag(let fromX, let fromY, let toX, let toY):
            return checkPoint(fromX, fromY) ?? checkPoint(toX, toY)
        case .dragWithButton(let fromX, let fromY, let toX, let toY, _):
            return checkPoint(fromX, fromY) ?? checkPoint(toX, toY)
        case .dragPath(let points, _):
            for point in points {
                if let reason = checkPoint(Double(point.x), Double(point.y)) { return reason }
            }
            return nil
        case .clickAtCursor:
            return checkPoint(Double(pointer.x), Double(pointer.y))
        case .dragFromCursor(let toX, let toY, let dx, let dy, _):
            if let toX, let toY { return checkPoint(toX, toY) }
            if let dx, let dy {
                return checkPoint(Double(pointer.x) + dx, Double(pointer.y) + dy)
            }
            return nil
        case .moveRelative(let dx, let dy):
            return checkPoint(Double(pointer.x) + dx, Double(pointer.y) + dy)
        default:
            return nil
        }
    }

    /// 任意线程可调、幂等：释放模型 hold 的键鼠与执行中瞬态 down，并清空登记表。
    @discardableResult
    public func releaseAllHeldInputs() -> ReleaseReport {
        eventLock.lock()
        defer { eventLock.unlock() }
        let batch = heldRegistry.takeAllForRelease()
        for record in batch.heldKeys + batch.transientKeys {
            postKeyUp(
                keyCode: record.keyCode,
                flags: record.flags,
                delivery: decisionForHeldTarget(record.target)
            )
        }
        let point = environment.pointerLocationProvider()
        for button in batch.heldMouseButtons + batch.transientMouseButtons {
            let (_, upType, cgButton) = mouseTypes(for: button)
            deliverMouse(type: upType, at: point, clickState: 1, button: cgButton)
        }
        return ReleaseReport(
            heldKeys: batch.heldKeys.count,
            heldMouseButtons: batch.heldMouseButtons.count,
            transientKeys: batch.transientKeys.count,
            transientMouseButtons: batch.transientMouseButtons.count
        )
    }

    /// 返回当前真实保持的修饰键/鼠标键 + 系统事件状态中的修饰键（去重、保持顺序）。
    public func heldModifierSnapshot(includeSystemFlags: Bool = true) -> [String] {
        var result: [String] = []
        func append(_ value: String) {
            if !value.isEmpty, !result.contains(value) { result.append(value) }
        }
        let snapshot = heldRegistry.snapshot()
        for raw in snapshot.keys {
            if let name = HeldModifierSnapshot.normalizeModifierName(raw) {
                append(name)
            }
        }
        for button in snapshot.mouseButtons { append("mouse:\(button)") }
        if includeSystemFlags {
            for name in HeldModifierSnapshot.currentSystemModifiers() { append(name) }
        }
        return result
    }

    private func emitSafetyLifecycle(
        _ phase: InputSafetyLifecycleEvent.Phase,
        kind: InputSafetyLifecycleEvent.Kind,
        checkID: String,
        action: Action,
        outcome: OfficialSafetyOutcome? = nil,
        explanation: String? = nil
    ) {
        let event = InputSafetyLifecycleEvent(
            checkID: checkID,
            kind: kind,
            phase: phase,
            actionSummary: action.summary,
            outcome: outcome,
            explanation: explanation
        )
        environment.safetyLifecycleObserver?(event)
    }

    public init(
        dryRun: Bool,
        safetyGate: SafetyGate = SafetyGate(),
        mapper: CoordinateMapper,
        confirmationProvider: ConfirmationProviding? = nil,
        confirmationTimeout: TimeInterval = InputExecutor.defaultConfirmationTimeout,
        config: InputExecutionConfig = InputExecutionConfig(),
        keyboardLayout: KeyboardLayoutMapper = KeyboardLayoutMapper.shared,
        environment: InputExecutorEnvironment = InputExecutorEnvironment(),
        safetyReviewer: ActionSafetyReviewer? = nil,
        notesHandler: NotesActionHandling? = nil,
        taskQueueHandler: TaskQueueActionHandling? = nil,
        accessibilityService: AccessibilityService = .shared,
        annotationHandler: AnnotationActionHandling = AnnotationOverlayController.shared
    ) {
        self.dryRun = dryRun
        self.notesHandler = notesHandler
        self.taskQueueHandler = taskQueueHandler
        self.annotationHandler = annotationHandler
        self.accessibilityService = accessibilityService
        self.safetyGate = safetyGate
        self.mapper = mapper
        self.confirmationProvider = confirmationProvider
        self.confirmationTimeout = ConfirmationRequest.normalizedTimeout(confirmationTimeout)
        self.config = config
        self.safetyReviewer = safetyReviewer ?? ActionSafetyReviewer(
            config: SafetyReviewConfig(
                enabled: config.autoSafetyReviewEnabled,
                strictness: config.safetyReviewStrictness
            )
        )
        self.keyboardLayout = keyboardLayout
        self.environment = environment
        // 使用进程私有事件源 + 自定义标记；不要用 .hidSystemState，否则本 App 注入的点击/按键
        // 会被物理输入监听误判为真实用户输入并误触发接管。
        self.eventSource = CGEventSource(stateID: .privateState)
    }

    /// 可中断的节奏等待（用于连续按键的通用最小节奏间隔，不写入动作历史/不计入动作数）。
    /// 返回 false 表示等待期间收到停止/取消信号，调用方应结束本轮。
    public func performPacingWait(milliseconds: Int) -> Bool {
        guard !dryRun else { return true }
        var remaining = max(0, milliseconds)
        let sliceMs = 25
        while remaining > 0 {
            if environment.cancelProvider() { return false }
            let step = min(sliceMs, remaining)
            environment.sleepMicroseconds(UInt32(step) * 1000)
            remaining -= step
        }
        return true
    }

    public func execute(_ action: Action, index: Int, total: Int) -> ExecutionRecord {
        execute(action, index: index, total: total, context: nil)
    }

    /// 队列消费者入口：由 QueuedAction 构造 ActionExecutionContext 后进入统一执行路径。
    public func executeQueued(_ queued: QueuedAction, index: Int, total: Int) -> ExecutionRecord {
        execute(queued.action, index: index, total: total, context: ActionExecutionContext(queuedAction: queued))
    }

    public func execute(_ action: Action, index: Int, total: Int, context executionContext: ActionExecutionContext?) -> ExecutionRecord {
        if environment.requiresFreshFrameToken {
            guard let token = executionContext?.frameToken else {
                return ExecutionRecord(action: action, outcome: .failed("截图已过期：缺少帧令牌，请重新观察"))
            }
            let currentIdentity = environment.captureIdentityProvider?()
            let now = Date(timeIntervalSince1970: environment.nowProvider())
            let decision = FrameFreshnessPolicy(maxAgeSeconds: FrameFreshnessPolicy.defaultMaxAgeSeconds).evaluate(
                token: token,
                current: currentIdentity,
                now: now
            )
            if case .stale(let reason) = decision {
                let message = "截图已过期：\(reason)，请重新观察"
                environment.auditLog("[frame] 截图已过期，拒绝执行 \(action.summary)：\(reason)")
                return ExecutionRecord(action: action, outcome: .failed(message))
            }
        }
        let context = environment.safetyContextProvider()
        let mapped: Action
        switch mapper.mapActionChecked(action) {
        case .success(let value):
            mapped = value
        case .failure(let error):
            let message = "canvas 坐标映射失败：\(error.localizedDescription)"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: action, outcome: .failed(message))
        }
        let pointer = environment.pointerLocationProvider()
        let gateCheckID = "gate-\(index)"
        emitSafetyLifecycle(.started, kind: .safetyGate, checkID: gateCheckID, action: action)
        let decision = safetyGate.evaluate(action: mapped, index: index, total: total, context: context, pointerLocation: pointer)
        switch decision {
        case .block(let reason):
            emitSafetyLifecycle(.finished, kind: .safetyGate, checkID: gateCheckID, action: action, outcome: .blocked, explanation: reason)
            environment.auditLog("[safety] SafetyGate blocked: \(action.summary) -> \(reason)")
            return ExecutionRecord(action: action, outcome: .blocked(reason))
        case .allow:
            emitSafetyLifecycle(.finished, kind: .safetyGate, checkID: gateCheckID, action: action, outcome: .allowed)
            break
        }

        // 前置安全复核（ActionSafetyReviewer）：仅在 SafetyGate 放行后执行；普通动作返回 .allow，不弹窗、不阻塞。
        let reviewCheckID = "review-\(index)"
        let reviewDecision = safetyReviewer.review(action: mapped)
        switch reviewDecision {
        case .allow:
            break
        case .block(let finding):
            let message = "Action blocked by auto-review: rule=\(finding.ruleID) category=\(finding.category.rawValue) \(finding.reason)"
            emitSafetyLifecycle(.started, kind: .guardianApproval, checkID: reviewCheckID, action: action)
            emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .blocked, explanation: message)
            environment.auditLog("[safety] Checking this action for safety: \(action.summary) -> rule=\(finding.ruleID)")
            environment.auditLog("[safety] \(message)")
            return ExecutionRecord(action: action, outcome: .blocked(message))
        case .requiresApproval(let finding):
            emitSafetyLifecycle(.started, kind: .guardianApproval, checkID: reviewCheckID, action: action)
            environment.auditLog("[safety] Checking this action for safety: \(action.summary) -> rule=\(finding.ruleID) (requires approval)")
            if dryRun {
                emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .cancelled, explanation: "dry-run 不请求安全复核确认")
                return ExecutionRecord(
                    action: action,
                    outcome: .dryRun("would require Guardian safety approval: rule=\(finding.ruleID) category=\(finding.category.rawValue) \(finding.reason)")
                )
            }
            guard let provider = confirmationProvider else {
                let message = "Action blocked by auto-review: rule=\(finding.ruleID) category=\(finding.category.rawValue) 需要安全复核确认但没有可用确认通道"
                emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .unavailable, explanation: message)
                environment.auditLog("[safety] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            let confirmationTitle = "Guardian 安全复核"
            if confirmationRepeatGuard.isDenied(action: action, title: confirmationTitle) {
                let message = "Action blocked by auto-review: rule=\(finding.ruleID) category=\(finding.category.rawValue) 此前已取消/拒绝，本次不再重复弹窗"
                emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .cancelled, explanation: message)
                environment.auditLog("[safety] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            let reason = "规则 [\(finding.ruleID)]：\(finding.reason)。允许一次仅执行本次动作；超时自动拒绝。"
            environment.auditLog("[safety] Guardian 安全复核等待用户决定: rule=\(finding.ruleID)")
            let timeout = ConfirmationRequest.normalizedTimeout(confirmationTimeout)
            let confirmation = provider.confirm(
                request: ConfirmationRequest(
                    commandID: executionContext?.commandID ?? "r0-c0",
                    streamSeq: executionContext?.streamSeq ?? 0,
                    action: action,
                    title: confirmationTitle,
                    reason: reason,
                    timeoutSeconds: timeout
                )
            )
            switch confirmation {
            case .allowOnce:
                if let recheck = recheckSafetyAfterApproval(action: action, mapped: mapped, index: index, total: total) {
                    let message = "放行后安全复核未通过：\(recheck)"
                    emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .blocked, explanation: message)
                    environment.auditLog("[safety] \(message)")
                    return ExecutionRecord(action: action, outcome: .blocked(message))
                }
                confirmationRepeatGuard.recordAllowed(action: action, title: confirmationTitle)
                emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .allowed, explanation: "allowed once")
                environment.auditLog("[safety] Guardian 安全复核已允许一次: rule=\(finding.ruleID)")
            case .cancel(let cancelReason):
                confirmationRepeatGuard.recordDenied(action: action, title: confirmationTitle)
                let message = "Action blocked by auto-review: rule=\(finding.ruleID) category=\(finding.category.rawValue) approval denied: \(cancelReason)"
                emitSafetyLifecycle(.finished, kind: .guardianApproval, checkID: reviewCheckID, action: action, outcome: .cancelled, explanation: message)
                environment.auditLog("[safety] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
        }

        if case .taskStopped(let reason) = action {
            return ExecutionRecord(action: action, outcome: .stopped("模型请求安全停止（\(reason)），任务未按完成处理"))
        }
        if case .confirmAction(let x, let y, let delayMs) = action {
            let summary = "confirm 屏幕(\(fmt(x)), \(fmt(y)))"
            if dryRun {
                environment.auditLog("[confirm] dry-run 跳过交互确认门: \(summary)")
                return ExecutionRecord(action: action, outcome: .dryRun("would require interactive confirmation: \(summary)（未弹确认、未点击）"))
            }
            let confirmCheckID = "confirm-\(index)"
            emitSafetyLifecycle(.started, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action)
            guard let provider = confirmationProvider else {
                let message = "confirm 需要交互确认，但没有可用确认通道（安全失败，未点击）"
                emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .unavailable, explanation: message)
                environment.auditLog("[confirm] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            if environment.cancelProvider() {
                let message = "confirm 已取消：任务已停止（未点击）"
                emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .cancelled, explanation: message)
                environment.auditLog("[confirm] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            let confirmTitle = "操作确认"
            if confirmationRepeatGuard.isDenied(action: action, title: confirmTitle) {
                let message = "confirm 此前已取消/拒绝（未确认），本次不再重复弹窗、未点击"
                emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .cancelled, explanation: message)
                environment.auditLog("[confirm] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            environment.auditLog("[confirm] 等待用户确认: \(summary)")
            let timeout = ConfirmationRequest.normalizedTimeout(confirmationTimeout)
            let confirmation = provider.confirm(
                request: ConfirmationRequest(
                    commandID: executionContext?.commandID ?? "r0-c0",
                    streamSeq: executionContext?.streamSeq ?? 0,
                    action: action,
                    title: confirmTitle,
                    reason: "模型请求在屏幕(\(fmt(x)), \(fmt(y)))执行确认点击。允许一次仅执行本次点击；取消或超时将不点击。",
                    timeoutSeconds: timeout
                )
            )
            switch confirmation {
            case .cancel(let cancelReason):
                confirmationRepeatGuard.recordDenied(action: action, title: confirmTitle)
                let message = "confirm 未确认（\(cancelReason)），未点击"
                emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .cancelled, explanation: message)
                environment.auditLog("[confirm] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            case .allowOnce:
                confirmationRepeatGuard.recordAllowed(action: action, title: confirmTitle)
                if let recheck = recheckSafetyAfterApproval(action: action, mapped: mapped, index: index, total: total) {
                    let message = "放行后安全复核未通过：\(recheck)"
                    emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .blocked, explanation: message)
                    environment.auditLog("[confirm] \(message)")
                    return ExecutionRecord(action: action, outcome: .blocked(message))
                }
                guard environment.postEventAccessProvider() else {
                    let message = "confirm 已确认但缺少辅助功能/输入监控权限，未点击"
                    emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .unavailable, explanation: message)
                    environment.auditLog("[confirm] \(message)")
                    return ExecutionRecord(action: action, outcome: .blocked(message))
                }
                environment.auditLog("[confirm] 已允许一次: \(summary)")
                if delayMs > 0 {
                    sleepMicroseconds(UInt32(min(delayMs, 10_000)) * 1000)
                }
                if environment.cancelProvider() {
                    let message = "confirm 已取消：任务已停止（未点击）"
                    emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .cancelled, explanation: message)
                    environment.auditLog("[confirm] \(message)")
                    return ExecutionRecord(action: action, outcome: .blocked(message))
                }
                if let recheck = recheckSafetyAfterApproval(action: action, mapped: mapped, index: index, total: total) {
                    let message = "放行后安全复核未通过：\(recheck)"
                    emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .blocked, explanation: message)
                    environment.auditLog("[confirm] \(message)")
                    return ExecutionRecord(action: action, outcome: .blocked(message))
                }
                let point = CGPoint(x: x, y: y)
                postMouse(type: .mouseMoved, at: point, clickState: 0)
                sleepMicroseconds(20_000)
                postMouse(type: .leftMouseDown, at: point, clickState: 1)
                sleepMicroseconds(30_000)
                postMouse(type: .leftMouseUp, at: point, clickState: 1)
                emitSafetyLifecycle(.finished, kind: .interactiveConfirmation, checkID: confirmCheckID, action: action, outcome: .allowed, explanation: "allowed once")
                return ExecutionRecord(action: action, outcome: .executed("confirm 用户已确认 屏幕(\(fmt(x)), \(fmt(y)))"))
            }
        }
        if case .done(let message) = action {
            return ExecutionRecord(action: action, outcome: .done(message ?? ""))
        }
        if case .inspect(let query) = action {
            let info = SystemInspector.inspect(query: query, context: context, accessibilityService: accessibilityService)
            if dryRun {
                return ExecutionRecord(action: action, outcome: .dryRun("inspect -> \(info)"))
            }
            return ExecutionRecord(action: action, outcome: .executed("inspect -> \(info)"))
        }
        switch action {
        case .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink:
            if let handler = notesHandler, let outcome = handler.handleNoteAction(action, dryRun: dryRun) {
                return ExecutionRecord(action: action, outcome: outcome)
            }
            if dryRun {
                return ExecutionRecord(action: action, outcome: .dryRun("would \(action.summary)"))
            }
            return ExecutionRecord(action: action, outcome: .failed("笔记功能未配置（无可用笔记存储）"))
        default:
            break
        }
        if case .wait(let ms) = action {
            if dryRun {
                return ExecutionRecord(action: action, outcome: .dryRun("wait \(ms)ms（dry-run 不实际等待）"))
            }
            // 分片等待：每 50ms 检查一次取消/停止，避免长等待期间用户按停止无响应。
            let total = max(0, ms)
            var remaining = total
            let sliceMs = 50
            while remaining > 0 {
                if environment.cancelProvider() {
                    return ExecutionRecord(action: action, outcome: .executed("wait \(ms)ms（已中断）"))
                }
                let step = min(sliceMs, remaining)
                sleepMicroseconds(UInt32(step) * 1000)
                remaining -= step
            }
            return ExecutionRecord(action: action, outcome: .executed("wait \(ms)ms"))
        }
        switch action {
        case .axQuery, .axActions:
            return executeAXReadOnly(action, dryRun: dryRun)
        default:
            break
        }

        // 普通动作在 LIVE 模式下直接执行，不再逐次弹 Allow once 确认。
        // SafetyGate 已在上面完成受保护应用/密码框/Secure Input/危险快捷键/越界等硬拦截。
        let riskReason = RiskPolicy.riskReason(for: mapped)

        if dryRun {
            let detail: String
            switch mapped {
            case .click(let x, let y):
                detail = "would click 截图(\(fmtCoord(action))) -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .doubleClick(let x, let y):
                detail = "would double_click -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .rightClick(let x, let y):
                detail = "would right_click -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .move(let x, let y):
                detail = "would move -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .moveAxes:
                detail = "would \(mapped.summary)"
            case .drag(let fromX, let fromY, let toX, let toY):
                detail = "would drag -> 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"
            case .dragWithButton(let fromX, let fromY, let toX, let toY, let button):
                detail = "would drag (\(button)) -> 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"
            case .middleClick(let x, let y):
                detail = "would middle_click -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .clickCount(let x, let y, let count, let button, let pressMs):
                detail = "would click x\(count) (\(button), press \(pressMs)ms) -> 屏幕(\(fmt(x)), \(fmt(y)))"
            case .dragPath(let points, let durationMs):
                detail = "would drag_path \(points.count) 点 / \(durationMs)ms"
            case .focus(let target, let app):
                detail = "would focus \(target) (\(app ?? "frontmost"))"
            case .screenshotRegion(let x, let y, let width, let height, let toClipboard, let out):
                detail = "would screenshot_region 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height)) clipboard=\(toClipboard) out=\(out ?? "-")"
            case .drawArrow(let fromX, let fromY, let toX, let toY, _):
                detail = "would draw_arrow 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"
            case .drawArrowStyled(let fromX, let fromY, let toX, let toY, _, let lineWidth, let opacity):
                detail = "would draw_arrow 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY))) width=\(fmt(lineWidth)) opacity=\(fmt(opacity))"
            case .drawText(let x, let y, let text, _, let size):
                detail = "would draw_text 屏幕(\(fmt(x)), \(fmt(y))) size=\(size): \(text)"
            case .drawTextStyled(let x, let y, let text, _, let size, let background, let alignment, let opacity):
                detail = "would draw_text 屏幕(\(fmt(x)), \(fmt(y))) size=\(size) align=\(alignment) bg=\(background ?? "-") opacity=\(fmt(opacity)): \(text)"
            case .drawLine(let fromX, let fromY, let toX, let toY, _, _, _):
                detail = "would draw_line 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"
            case .drawRect(let x, let y, let width, let height, _, _, _):
                detail = "would draw_rect 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"
            case .drawEllipse(let x, let y, let width, let height, _, _, _):
                detail = "would draw_ellipse 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"
            case .drawHighlight(let x, let y, let width, let height, _, _):
                detail = "would draw_highlight 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"
            case .drawPath(let points, _, _, _):
                detail = "would draw_path \(points.count) 点"
            case .drawBadge(let x, let y, let number, _, let size, _):
                detail = "would draw_badge 屏幕(\(fmt(x)), \(fmt(y))) number=\(number.map(String.init) ?? "auto") size=\(size)"
            case .spotlight(let x, let y, let width, let height, _):
                detail = "would spotlight 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"
            case .dimScreen(let x, let y, let width, let height, _):
                if let x, let y, let width, let height {
                    detail = "would dim_screen 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"
                } else {
                    detail = "would dim_screen full"
                }
            case .undoAnnotation:
                detail = "would undo_annotation"
            case .redoAnnotation:
                detail = "would redo_annotation"
            case .removeAnnotation(let id):
                detail = "would remove_annotation id=\(id)"
            case .invertScreen:
                detail = "would invert_screen"
            case .clipboardRead:
                detail = "would clipboard_read（dry-run 不读取剪贴板）"
            case .clipboardWrite(let text):
                detail = "would clipboard_write \(text.count) 字符"
            case .clipboardClear:
                detail = "would clipboard_release"
            case .clearAnnotations:
                detail = "would clear_annotations"
            default:
                detail = "would \(mapped.summary)"
            }
            let riskNote = riskReason.map { "（LIVE 将直接执行；风险提示：\($0)）" } ?? ""
            return ExecutionRecord(action: action, outcome: .dryRun(detail + riskNote))
        }

        let needsEventPermission: Bool
        switch mapped {
        case .clipboardRead, .clipboardWrite, .clipboardClear, .screenshotRegion,
             .drawArrow, .drawArrowStyled, .drawText, .drawTextStyled, .drawLine, .drawRect, .drawEllipse,
             .drawHighlight, .drawPath, .drawPlatter, .drawArc, .drawAngle, .drawInk,
             .drawBadge, .spotlight, .dimScreen, .undoAnnotation, .redoAnnotation,
             .removeAnnotation, .clearAnnotations, .clearAnnotationsOn, .canvasOperation, .taskActivate, .taskDismiss,
             .invertScreen, .wait, .done, .inspect,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink,
             .axQuery, .axActions, .axPress, .axFocus, .axSetValue, .axSelect, .axShowMenu, .axConfirm, .axRaiseWindow:
            needsEventPermission = false
        case .focus(let target, _):
            needsEventPermission = FocusService.normalize(target) == "next_control"
        default:
            needsEventPermission = true
        }
        if needsEventPermission && !environment.postEventAccessProvider() {
            return ExecutionRecord(
                action: action,
                outcome: .blocked("缺少辅助功能/输入监控权限（CGPreflightPostEventAccess=false）；请在系统设置授权后重试，或先用 --dry-run")
            )
        }

        // 物理输入避让：执行 click/key/type/scroll 前等待物理输入静止；有上限且可被停止/取消中断。
        let quietGate = PhysicalInputQuietGate(config: config)
        let quietResult = quietGate.wait(
            for: mapped,
            lastPhysicalInput: { self.environment.lastPhysicalInputProvider() },
            now: { self.environment.nowProvider() },
            sleepMicroseconds: { self.environment.sleepMicroseconds($0) },
            shouldCancel: { self.environment.cancelProvider() }
        )
        if quietResult.cancelled {
            return ExecutionRecord(action: action, outcome: .blocked("任务已取消（等待物理输入静止时中断）"))
        }

        // 点击前先记录坐标命中的外部应用，随后键盘输入即使前台仍是 Skydive 也能找回目标。
        noteClickTargetIfNeeded(mapped)

        switch mapped {
        case .click(let x, let y):
            let point = CGPoint(x: x, y: y)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .leftMouseDown, at: point, clickState: 1)
            sleepMicroseconds(30_000)
            postMouse(type: .leftMouseUp, at: point, clickState: 1)
            return ExecutionRecord(action: action, outcome: .executed("click 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .doubleClick(let x, let y):
            let point = CGPoint(x: x, y: y)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .leftMouseDown, at: point, clickState: 1)
            sleepMicroseconds(30_000)
            postMouse(type: .leftMouseUp, at: point, clickState: 1)
            sleepMicroseconds(60_000)
            postMouse(type: .leftMouseDown, at: point, clickState: 2)
            sleepMicroseconds(30_000)
            postMouse(type: .leftMouseUp, at: point, clickState: 2)
            return ExecutionRecord(action: action, outcome: .executed("double_click 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .rightClick(let x, let y):
            let point = CGPoint(x: x, y: y)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .rightMouseDown, at: point, clickState: 1, button: .right)
            sleepMicroseconds(30_000)
            postMouse(type: .rightMouseUp, at: point, clickState: 1, button: .right)
            return ExecutionRecord(action: action, outcome: .executed("right_click 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .move(let x, let y):
            postMouse(type: .mouseMoved, at: CGPoint(x: x, y: y), clickState: 0)
            return ExecutionRecord(action: action, outcome: .executed("move 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .moveAxes(let xAxis, let yAxis):
            let current = environment.pointerLocationProvider()
            let point = Self.resolveMoveAxes(xAxis, yAxis, current: current)
            let recheck = safetyGate.checkDisplayPoint(point, context: context)
            if case .block(let reason) = recheck {
                return ExecutionRecord(action: action, outcome: .blocked(reason))
            }
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            return ExecutionRecord(action: action, outcome: .executed("move 屏幕(\(fmt(point.x)), \(fmt(point.y)))"))
        case .drag(let fromX, let fromY, let toX, let toY):
            let start = CGPoint(x: fromX, y: fromY)
            let end = CGPoint(x: toX, y: toY)
            postMouse(type: .mouseMoved, at: start, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .leftMouseDown, at: start, clickState: 1)
            sleepMicroseconds(30_000)
            let steps = 10
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                postMouse(type: .leftMouseDragged, at: point, clickState: 1)
                sleepMicroseconds(15_000)
            }
            postMouse(type: .leftMouseUp, at: end, clickState: 1)
            return ExecutionRecord(action: action, outcome: .executed("drag 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"))
        case .dragWithButton(let fromX, let fromY, let toX, let toY, let button):
            let start = CGPoint(x: fromX, y: fromY)
            let end = CGPoint(x: toX, y: toY)
            let (downType, upType, cgButton) = mouseTypes(for: button)
            let dragType: CGEventType
            switch button {
            case "right": dragType = .rightMouseDragged
            case "middle": dragType = .otherMouseDragged
            default: dragType = .leftMouseDragged
            }
            postMouse(type: .mouseMoved, at: start, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: downType, at: start, clickState: 1, button: cgButton)
            sleepMicroseconds(30_000)
            let steps = 10
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                postMouse(type: dragType, at: point, clickState: 1, button: cgButton)
                sleepMicroseconds(15_000)
            }
            postMouse(type: upType, at: end, clickState: 1, button: cgButton)
            return ExecutionRecord(action: action, outcome: .executed("drag (\(button)) 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"))
        case .type(let text):
            let prepared = keyboardDelivery(for: action)
            guard let delivery = prepared.delivery else { return prepared.failure! }
            guard typeText(text, delivery: delivery) else {
                return ExecutionRecord(action: action, outcome: .blocked("任务已取消（type 已中断，已补发按键 up）"))
            }
            return ExecutionRecord(action: action, outcome: .executed("type \(text.count) 字符 delivery=\(delivery.note)"))
        case .key(let name):
            guard let resolved = KeyMap.resolve(name, layout: keyboardLayout) else {
                return ExecutionRecord(action: action, outcome: .failed("未知按键名: \(name)"))
            }
            let prepared = keyboardDelivery(for: action)
            guard let delivery = prepared.delivery else { return prepared.failure! }
            guard postKey(keyCode: resolved.keyCode, flags: resolved.flags, delivery: delivery, name: name) else {
                return ExecutionRecord(action: action, outcome: .blocked("任务已取消（key 未执行）"))
            }
            return ExecutionRecord(action: action, outcome: .executed("key \(name) [code=\(resolved.keyCode) flags=\(resolved.flags.rawValue)] delivery=\(delivery.note)"))
        case .hold(let name):
            guard let resolved = KeyMap.resolve(name, layout: keyboardLayout) else {
                return ExecutionRecord(action: action, outcome: .failed("未知按键名: \(name)"))
            }
            let prepared = keyboardDelivery(for: action)
            guard let delivery = prepared.delivery else { return prepared.failure! }
            eventLock.lock()
            heldRegistry.registerHeldKey(HeldKeyRecord(
                keyCode: resolved.keyCode,
                flags: resolved.flags,
                target: delivery.target,
                name: name
            ))
            postKeyDown(keyCode: resolved.keyCode, flags: resolved.flags, delivery: delivery)
            eventLock.unlock()
            return ExecutionRecord(action: action, outcome: .executed("hold \(name) delivery=\(delivery.note)"))
        case .release(let name):
            eventLock.lock()
            defer { eventLock.unlock() }
            if let name {
                guard let resolved = KeyMap.resolve(name, layout: keyboardLayout) else {
                    return ExecutionRecord(action: action, outcome: .failed("未知按键名: \(name)"))
                }
                let stored = heldRegistry.heldKey(keyCode: resolved.keyCode)?.target
                let delivery = stored.map(decisionForHeldTarget) ?? deliveryDecision()
                postKeyUp(keyCode: resolved.keyCode, flags: resolved.flags, delivery: delivery)
                _ = heldRegistry.removeHeldKey(keyCode: resolved.keyCode)
                return ExecutionRecord(action: action, outcome: .executed("release \(name) delivery=\(delivery.note)"))
            }
            let released = heldRegistry.takeAllHeldKeys()
            for held in released {
                let delivery = decisionForHeldTarget(held.target)
                postKeyUp(keyCode: held.keyCode, flags: held.flags, delivery: delivery)
            }
            // 官方 v1 `release` 无参数清除全部保持状态：本地同时释放保持的鼠标键。
            let point = environment.pointerLocationProvider()
            let releasedMouseButtons = heldRegistry.takeAllHeldMouseButtons()
            for button in releasedMouseButtons {
                let (_, upType, cgButton) = mouseTypes(for: button)
                postMouse(type: upType, at: point, clickState: 1, button: cgButton)
            }
            let mouseNote = releasedMouseButtons.isEmpty ? "" : ", mouse \(releasedMouseButtons.count)"
            return ExecutionRecord(action: action, outcome: .executed("release all (\(released.count)\(mouseNote))"))
        case .middleClick(let x, let y):
            let point = CGPoint(x: x, y: y)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .otherMouseDown, at: point, clickState: 1, button: .center)
            sleepMicroseconds(30_000)
            postMouse(type: .otherMouseUp, at: point, clickState: 1, button: .center)
            return ExecutionRecord(action: action, outcome: .executed("middle_click 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .clickCount(let x, let y, let count, let button, let pressMs):
            let point = CGPoint(x: x, y: y)
            let (downType, upType, cgButton) = mouseTypes(for: button)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            sleepMicroseconds(20_000)
            for state in 1...max(1, count) {
                postMouse(type: downType, at: point, clickState: Int64(state), button: cgButton)
                sleepMicroseconds(UInt32(max(20, pressMs)) * 1000)
                postMouse(type: upType, at: point, clickState: Int64(state), button: cgButton)
                sleepMicroseconds(60_000)
            }
            return ExecutionRecord(action: action, outcome: .executed("click x\(count) \(button) 屏幕(\(fmt(x)), \(fmt(y)))"))
        case .clickAtCursor(let button, let count, let pressMs):
            let point = environment.pointerLocationProvider()
            switch safetyGate.checkDisplayPoint(point, context: environment.safetyContextProvider()) {
            case .block(let reason):
                return ExecutionRecord(action: action, outcome: .blocked("click_at_cursor 执行前边界复核失败：\(reason)"))
            case .allow:
                break
            }
            let (downType, upType, cgButton) = mouseTypes(for: button)
            for state in 1...max(1, count) {
                postMouse(type: downType, at: point, clickState: Int64(state), button: cgButton)
                sleepMicroseconds(UInt32(max(20, pressMs)) * 1000)
                postMouse(type: upType, at: point, clickState: Int64(state), button: cgButton)
                sleepMicroseconds(40_000)
            }
            return ExecutionRecord(action: action, outcome: .executed("click_at_cursor x\(max(1, count)) \(button) 屏幕(\(fmt(point.x)), \(fmt(point.y)))"))
        case .dragFromCursor(let toX, let toY, let dx, let dy, let button):
            let start = environment.pointerLocationProvider()
            let end: CGPoint
            if let toX, let toY { end = CGPoint(x: toX, y: toY) }
            else if let dx, let dy { end = CGPoint(x: start.x + dx, y: start.y + dy) }
            else { return ExecutionRecord(action: action, outcome: .failed("drag_from_cursor 缺少目标")) }
            switch safetyGate.checkDisplayPoint(end, context: environment.safetyContextProvider()) {
            case .block(let reason):
                return ExecutionRecord(action: action, outcome: .blocked("drag_from_cursor 执行前目标边界复核失败：\(reason)"))
            case .allow:
                break
            }
            let (downType, upType, cgButton) = mouseTypes(for: button)
            let dragType: CGEventType
            switch button {
            case "right": dragType = .rightMouseDragged
            case "middle": dragType = .otherMouseDragged
            default: dragType = .leftMouseDragged
            }
            postMouse(type: downType, at: start, clickState: 1, button: cgButton)
            sleepMicroseconds(20_000)
            let steps = 8
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                postMouse(type: dragType, at: point, clickState: 1, button: cgButton)
                sleepMicroseconds(12_000)
            }
            postMouse(type: upType, at: end, clickState: 1, button: cgButton)
            return ExecutionRecord(action: action, outcome: .executed("drag_from_cursor 屏幕(\(fmt(start.x)), \(fmt(start.y))) -> (\(fmt(end.x)), \(fmt(end.y))) \(button)"))
        case .moveRelative(let dx, let dy):
            let current = environment.pointerLocationProvider()
            let point = CGPoint(x: current.x + dx, y: current.y + dy)
            postMouse(type: .mouseMoved, at: point, clickState: 0)
            return ExecutionRecord(action: action, outcome: .executed("move_relative 屏幕(\(fmt(point.x)), \(fmt(point.y)))"))
        case .dragPath(let points, let durationMs):
            guard let first = points.first, let last = points.last else {
                return ExecutionRecord(action: action, outcome: .failed("drag_path 路径为空"))
            }
            if environment.cancelProvider() {
                return ExecutionRecord(action: action, outcome: .blocked("任务已取消（drag_path 开始前已中断）"))
            }
            postMouse(type: .mouseMoved, at: first, clickState: 0)
            sleepMicroseconds(20_000)
            if environment.cancelProvider() {
                return ExecutionRecord(action: action, outcome: .blocked("任务已取消（drag_path 开始前已中断）"))
            }
            var mouseReleased = false
            func releaseMouse(at point: CGPoint) {
                guard !mouseReleased else { return }
                mouseReleased = true
                postMouse(type: .leftMouseUp, at: point, clickState: 1)
            }
            defer { releaseMouse(at: last) }
            postMouse(type: .leftMouseDown, at: first, clickState: 1)
            let totalMs = max(50, min(30_000, durationMs))
            let segments = max(1, points.count - 1)
            let perSegmentUs = UInt32(Double(totalMs) * 1000.0 / Double(max(1, segments * 8)))
            for idx in 0..<segments {
                let a = points[idx]
                let b = points[idx + 1]
                for step in 1...8 {
                    let t = CGFloat(step) / 8.0
                    let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    if environment.cancelProvider() {
                        releaseMouse(at: p)
                        return ExecutionRecord(action: action, outcome: .blocked("任务已取消（drag_path 已中断，已补发 mouse up）"))
                    }
                    postMouse(type: .leftMouseDragged, at: p, clickState: 1)
                    sleepMicroseconds(perSegmentUs)
                }
            }
            if environment.cancelProvider() {
                releaseMouse(at: last)
                return ExecutionRecord(action: action, outcome: .blocked("任务已取消（drag_path 已中断，已补发 mouse up）"))
            }
            releaseMouse(at: last)
            return ExecutionRecord(action: action, outcome: .executed("drag_path 屏幕(\(fmt(last.x)), \(fmt(last.y)))"))
        case .holdMouse(let button):
            let point = environment.pointerLocationProvider()
            let (downType, _, cgButton) = mouseTypes(for: button)
            eventLock.lock()
            postMouse(type: downType, at: point, clickState: 1, button: cgButton)
            heldRegistry.promoteTransientMouseToHeld(button)
            eventLock.unlock()
            return ExecutionRecord(action: action, outcome: .executed("mouse_button_hold \(button)"))
        case .releaseMouse(let button):
            eventLock.lock()
            defer { eventLock.unlock() }
            let point = environment.pointerLocationProvider()
            let buttons = button.map { [$0] } ?? heldRegistry.takeAllHeldMouseButtons()
            for b in buttons {
                let (_, upType, cgButton) = mouseTypes(for: b)
                postMouse(type: upType, at: point, clickState: 1, button: cgButton)
            }
            if let button {
                _ = heldRegistry.removeHeldMouse(button)
            }
            return ExecutionRecord(action: action, outcome: .executed("mouse_button_release \(button ?? "all")"))
        case .clipboardRead:
            let text = ClipboardService.read()
            return ExecutionRecord(action: action, outcome: .executed("clipboard_read -> \(text)"))
        case .clipboardWrite(let text):
            let ok = ClipboardService.write(text)
            return ExecutionRecord(action: action, outcome: ok ? .executed("clipboard_write \(text.count) 字符") : .failed("写入剪贴板失败"))
        case .clipboardClear:
            let ok = ClipboardService.clear()
            return ExecutionRecord(action: action, outcome: ok ? .executed("clipboard_release") : .failed("清空剪贴板失败"))
        case .screenshotRegion(let x, let y, let width, let height, let toClipboard, let out):
            let result = captureRegionSync(region: CGRect(x: x, y: y, width: width, height: height))
            guard result.ok, let data = result.data else {
                return ExecutionRecord(action: action, outcome: .failed(result.message))
            }
            var notes = ["screenshot_region \(Int(width))x\(Int(height)) (\(data.count) bytes)"]
            if let out, !out.isEmpty {
                do {
                    let url = URL(fileURLWithPath: out)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                    notes.append("保存 \(out)")
                } catch {
                    return ExecutionRecord(action: action, outcome: .failed("区域截图保存失败: \(error.localizedDescription)"))
                }
            }
            if toClipboard {
                if writeImageToPasteboard(data) {
                    notes.append("已写入剪贴板")
                } else {
                    notes.append("剪贴板写入失败")
                }
            }
            return ExecutionRecord(action: action, outcome: .executed(notes.joined(separator: "；")))
        case .focus(let target, let app):
            let normalized = FocusService.normalize(target)
            if normalized == "next_control" {
                let prepared = keyboardDelivery(for: action)
                guard let delivery = prepared.delivery else { return prepared.failure! }
                guard postKey(keyCode: 48, flags: [], delivery: delivery, name: "tab") else {
                    return ExecutionRecord(action: action, outcome: .blocked("任务已取消（focus 未执行）"))
                }
                return ExecutionRecord(action: action, outcome: .executed("focus next_control (Tab) delivery=\(delivery.note)"))
            }
            let outcome = FocusService.perform(target: target, appHint: app)
            return ExecutionRecord(action: action, outcome: outcome.ok ? .executed("focus \(normalized): \(outcome.detail)") : .failed(outcome.detail))
        case .drawArrow, .drawArrowStyled, .drawText, .drawTextStyled, .drawLine, .drawRect, .drawEllipse,
             .drawHighlight, .drawPath, .drawPlatter, .drawArc, .drawAngle, .drawInk, .drawBadge, .spotlight, .dimScreen,
             .undoAnnotation, .redoAnnotation, .removeAnnotation,
             .clearAnnotations, .clearAnnotationsOn, .invertScreen:
            return executeAnnotationAction(mapped, original: action)
        case .canvasOperation:
            if case .canvasOperation(let op, let canvasID, let title, let originX, let originY, let width, let height) = mapped {
                return executeCanvasOperation(
                    op: op,
                    canvasID: canvasID,
                    title: title,
                    originX: originX,
                    originY: originY,
                    width: width,
                    height: height,
                    original: action
                )
            }
            return ExecutionRecord(action: action, outcome: .failed("canvas 坐标映射失败：映射结果不是 canvas 操作"))
        case .taskActivate(let taskID):
            guard let handler = taskQueueHandler else {
                return ExecutionRecord(action: action, outcome: .failed("本地任务队列未接入，无法 activate \(taskID)"))
            }
            let result = handler.activateTask(id: taskID)
            environment.auditLog("[queue] activate \(taskID) -> ok=\(result.ok) \(result.message)")
            return ExecutionRecord(action: action, outcome: result.ok ? .executed(result.message) : .failed(result.message))
        case .taskDismiss(let taskID):
            guard let handler = taskQueueHandler else {
                return ExecutionRecord(action: action, outcome: .failed("本地任务队列未接入，无法 dismiss \(taskID)"))
            }
            let result = handler.dismissTask(id: taskID)
            environment.auditLog("[queue] dismiss \(taskID) -> ok=\(result.ok) \(result.message)")
            return ExecutionRecord(action: action, outcome: result.ok ? .executed(result.message) : .failed(result.message))
        case .scroll(let dx, let dy):
            postScroll(dx: dx, dy: dy)
            return ExecutionRecord(action: action, outcome: .executed("scroll dx=\(fmt(dx)) dy=\(fmt(dy))"))
        case .axPress(let target, let allowFallback):
            return executeAXMutation(action, allowFallback: allowFallback, context: context, outcome: accessibilityService.performPress(target: target, allowFallback: allowFallback))
        case .axConfirm(let target, let allowFallback):
            return executeAXMutation(action, allowFallback: allowFallback, context: context, outcome: accessibilityService.performConfirm(target: target, allowFallback: allowFallback))
        case .axFocus(let target):
            return executeAXMutation(action, allowFallback: false, context: context, outcome: accessibilityService.performFocus(target: target))
        case .axSetValue(let target, let value):
            return executeAXMutation(action, allowFallback: false, context: context, outcome: accessibilityService.performSetValue(target: target, value: value))
        case .axSelect(let target):
            return executeAXMutation(action, allowFallback: false, context: context, outcome: accessibilityService.performSelect(target: target))
        case .axShowMenu(let target):
            return executeAXMutation(action, allowFallback: false, context: context, outcome: accessibilityService.performShowMenu(target: target))
        case .axRaiseWindow(let title):
            return executeAXMutation(action, allowFallback: false, context: context, outcome: accessibilityService.performRaiseWindow(title: title))
        case .confirmAction:
            // 已在 execute 前段通过确认门处理；此处仅防御性兜底，绝不直接点击。
            return ExecutionRecord(action: action, outcome: .blocked("confirm 未经过确认门，已拒绝执行"))
        case .taskStopped(let reason):
            return ExecutionRecord(action: action, outcome: .stopped("模型请求安全停止（\(reason)），任务未按完成处理"))
        case .wait, .done, .inspect, .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink, .axQuery, .axActions:
            return ExecutionRecord(action: action, outcome: .executed("noop"))
        }
    }

    // MARK: - AX 执行辅助

    private func executeAXReadOnly(_ action: Action, dryRun: Bool) -> ExecutionRecord {
        switch action {
        case .axQuery(let spec):
            if dryRun {
                return ExecutionRecord(action: action, outcome: .dryRun("would ax_query \(spec.summary)"))
            }
            let outcome = accessibilityService.query(spec)
            if let error = outcome.errorMessage {
                environment.auditLog("[ax] ax_query failed: \(error)")
                return ExecutionRecord(action: action, outcome: outcome.snapshot.permissionDenied ? .blocked(error) : .failed(error))
            }
            var header = "ax_query \(spec.summary) -> 匹配 \(outcome.matches.count) 个元素"
            if let app = outcome.snapshot.appName, !app.isEmpty { header += " app=\(app)" }
            if let window = outcome.snapshot.windowTitle, !window.isEmpty { header += " window=\"\(window.prefix(60))\"" }
            if outcome.snapshot.truncated { header += " truncated=true" }
            let rendered = AXContextRenderer.formatQueryResults(outcome.matches, maxChars: 3000)
            environment.auditLog("[ax] ax_query \(spec.summary) -> matches=\(outcome.matches.count)")
            return ExecutionRecord(action: action, outcome: .executed(header + "\n" + rendered))
        case .axActions(let target):
            if dryRun {
                return ExecutionRecord(action: action, outcome: .dryRun("would ax_actions target=\(target?.summary ?? "focused")"))
            }
            let outcome = accessibilityService.actionsList(target: target)
            environment.auditLog("[ax] ax_actions \(target?.summary ?? "focused") -> success=\(outcome.success)")
            if outcome.permissionDenied {
                return ExecutionRecord(action: action, outcome: .blocked(outcome.message))
            }
            return ExecutionRecord(action: action, outcome: outcome.success ? .executed("ax_actions -> \(outcome.message)") : .failed(outcome.message))
        default:
            return ExecutionRecord(action: action, outcome: .executed("noop"))
        }
    }

    private func executeAXMutation(_ action: Action, allowFallback: Bool, context: SafetyContext, outcome: AXOperationOutcome) -> ExecutionRecord {
        if outcome.success {
            environment.auditLog("[ax] \(action.name) success: \(outcome.message)")
            return ExecutionRecord(action: action, outcome: .executed("\(action.name) -> \(outcome.message)"))
        }
        if outcome.needsCoordinateFallback, allowFallback, let center = outcome.fallbackCenter {
            let bounds = context.screenBounds.insetBy(dx: -2, dy: -2)
            guard center.x.isFinite, center.y.isFinite, bounds.contains(center) else {
                let message = "\(action.name) AX 操作失败（\(outcome.message)），且元素中心坐标 (\(fmt(center.x)), \(fmt(center.y))) 超出屏幕范围，取消回退点击"
                environment.auditLog("[ax] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            guard environment.postEventAccessProvider() else {
                let message = "\(action.name) AX 操作失败（\(outcome.message)），回退坐标点击缺少辅助功能/输入监控权限（CGPreflightPostEventAccess=false）"
                environment.auditLog("[ax] \(message)")
                return ExecutionRecord(action: action, outcome: .blocked(message))
            }
            postMouse(type: .mouseMoved, at: center, clickState: 0)
            sleepMicroseconds(20_000)
            postMouse(type: .leftMouseDown, at: center, clickState: 1)
            sleepMicroseconds(30_000)
            postMouse(type: .leftMouseUp, at: center, clickState: 1)
            environment.auditLog("[ax] \(action.name) fallback click at 屏幕(\(fmt(center.x)), \(fmt(center.y))) after AX failure: \(outcome.message)")
            return ExecutionRecord(action: action, outcome: .executed("\(action.name) -> \(outcome.message)；已回退元素中心坐标点击 屏幕(\(fmt(center.x)), \(fmt(center.y)))"))
        }
        if outcome.permissionDenied {
            environment.auditLog("[ax] \(action.name) permission denied")
            return ExecutionRecord(action: action, outcome: .blocked(outcome.message))
        }
        environment.auditLog("[ax] \(action.name) failed: \(outcome.message)")
        return ExecutionRecord(action: action, outcome: .failed("\(action.name) 失败: \(outcome.message)"))
    }

    private func mouseTypes(for button: String) -> (CGEventType, CGEventType, CGMouseButton) {
        switch button {
        case "right": return (.rightMouseDown, .rightMouseUp, .right)
        case "middle": return (.otherMouseDown, .otherMouseUp, .center)
        default: return (.leftMouseDown, .leftMouseUp, .left)
        }
    }

    private func captureRegionSync(region: CGRect) -> (ok: Bool, data: Data?, message: String) {
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var result: (ok: Bool, data: Data?, message: String) = (false, nil, "区域截图超时")
        }
        let box = Box()
        Task.detached {
            do {
                let captured = try await ScreenCaptureService.captureRegionJPEG(region: region, maxLongEdge: 2048, jpegQuality: 0.9)
                box.result = (true, captured.jpegData, "ok")
            } catch {
                box.result = (false, nil, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 8)
        return box.result
    }

    private func writeImageToPasteboard(_ data: Data) -> Bool {
        let action = { () -> Bool in
            guard let image = NSImage(data: data), let tiff = image.tiffRepresentation else { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.setData(tiff, forType: .tiff)
        }
        if Thread.isMainThread { return action() }
        return DispatchQueue.main.sync(execute: action)
    }

    private func fmtCoord(_ action: Action) -> String {
        switch action {
        case .click(let x, let y), .doubleClick(let x, let y), .rightClick(let x, let y),
             .middleClick(let x, let y), .move(let x, let y):
            return "\(fmt(x)), \(fmt(y))"
        default:
            return ""
        }
    }

    private static func resolveMoveAxes(_ xAxis: MoveAxis?, _ yAxis: MoveAxis?, current: CGPoint) -> CGPoint {
        func coordinate(_ axis: MoveAxis?, current: CGFloat) -> CGFloat {
            switch axis {
            case .absolute(let value): return CGFloat(value)
            case .relative(let delta): return current + CGFloat(delta)
            case nil: return current
            }
        }
        return CGPoint(
            x: coordinate(xAxis, current: current.x),
            y: coordinate(yAxis, current: current.y)
        )
    }

    private func fmt(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    private func sleepMicroseconds(_ microseconds: UInt32) {
        guard microseconds > 0 else { return }
        environment.sleepMicroseconds(microseconds)
    }

    private enum KeyboardPreparationFailure: Error {
        case blocked(String)
        case failed(String)
    }

    private func deliveryDecision() -> EventDeliveryDecision {
        let pid = environment.targetPIDProvider()
        let alive = pid.map { environment.processAliveProvider($0) } ?? false
        return EventDeliveryPolicy.decide(
            configured: config.postKeyboardToTargetProcess,
            targetPID: pid,
            ownPID: environment.ownPID,
            targetAlive: alive
        )
    }

    private func recordExternalTarget(_ pid: Int32) {
        guard pid > 0, pid != environment.ownPID else { return }
        lastExternalTargetPID = pid
        environment.externalTargetObserver(pid)
    }

    private func recordClickTarget(at point: CGPoint) {
        guard let pid = environment.targetPIDAtPointProvider(point),
              pid > 0,
              pid != environment.ownPID,
              environment.processAliveProvider(pid) else { return }
        lastClickedTargetPID = pid
        recordExternalTarget(pid)
    }

    private func noteClickTargetIfNeeded(_ mapped: Action) {
        switch mapped {
        case .click(let x, let y),
             .doubleClick(let x, let y),
             .rightClick(let x, let y),
             .middleClick(let x, let y),
             .clickCount(let x, let y, _, _, _):
            recordClickTarget(at: CGPoint(x: x, y: y))
        case .drag(let fromX, let fromY, _, _), .dragWithButton(let fromX, let fromY, _, _, _):
            recordClickTarget(at: CGPoint(x: fromX, y: fromY))
        case .clickAtCursor, .dragFromCursor:
            recordClickTarget(at: environment.pointerLocationProvider())
        case .dragPath(let points, _):
            if let first = points.first { recordClickTarget(at: first) }
        default:
            break
        }
    }

    /// 键盘动作执行前解析外部目标应用、必要时激活并确认前台，然后返回投递决策。
    private func prepareKeyboardTarget() -> Result<EventDeliveryDecision, KeyboardPreparationFailure> {
        let frontmost = environment.targetPIDProvider()
        let fallbackExternal = lastExternalTargetPID ?? environment.lastExternalTargetPIDProvider()
        let selection = KeyboardTargetResolver.select(
            frontmostPID: frontmost,
            ownPID: environment.ownPID,
            lastClickedPID: lastClickedTargetPID,
            lastExternalPID: fallbackExternal,
            isAlive: environment.processAliveProvider
        )
        guard let pid = selection.pid else {
            if frontmost == environment.ownPID {
                return .failure(.blocked("键盘输入前无法确定外部目标应用：当前前台是 Skydive RE 自身且没有最近的外部点击/应用；拒绝把键盘事件误发给 Skydive"))
            }
            // 没有前台应用/前台进程已退出时保留原有全局回退语义（不涉及 Skydive 自身）。
            let alive = frontmost.map { environment.processAliveProvider($0) } ?? false
            let delivery = EventDeliveryPolicy.decide(
                configured: config.postKeyboardToTargetProcess,
                targetPID: frontmost,
                ownPID: environment.ownPID,
                targetAlive: alive,
                targetIsForeground: false
            )
            return .success(delivery)
        }
        recordExternalTarget(pid)
        let initialFrontmost = environment.targetPIDProvider()
        var confirmed = initialFrontmost == pid
        if confirmed {
            environment.auditLog("[focus] keyboard target pid=\(pid) source=\(selection.source) already-frontmost")
        } else {
            let activated = environment.applicationActivator(pid)
            environment.auditLog("[focus] keyboard activate pid=\(pid) source=\(selection.source) ok=\(activated); frontmostBefore=\(initialFrontmost ?? -1)")
            confirmed = environment.targetPIDProvider() == pid
            if !confirmed {
                for _ in 0..<environment.focusConfirmationPollAttempts {
                    environment.sleepMicroseconds(environment.focusConfirmationPollIntervalMicroseconds)
                    if environment.targetPIDProvider() == pid {
                        confirmed = true
                        break
                    }
                }
            }
            if !confirmed {
                let current = environment.targetPIDProvider() ?? -1
                return .failure(.failed("键盘输入前无法让目标应用 pid=\(pid)（来源=\(selection.source)）成为前台（当前前台=\(current)），未发送输入"))
            }
            environment.auditLog("[focus] keyboard target pid=\(pid) confirmed-frontmost after activation")
        }
        // 目标确认前台后，键盘/文本统一走全局 HID；旧 setting=true 不再强制 postToPid。
        let delivery = EventDeliveryPolicy.decide(
            configured: config.postKeyboardToTargetProcess,
            targetPID: pid,
            ownPID: environment.ownPID,
            targetAlive: environment.processAliveProvider(pid),
            targetIsForeground: true
        )
        return .success(delivery)
    }

    private func keyboardDelivery(for action: Action) -> (delivery: EventDeliveryDecision?, failure: ExecutionRecord?) {
        switch prepareKeyboardTarget() {
        case .success(let delivery):
            return (delivery, nil)
        case .failure(.blocked(let reason)):
            return (nil, ExecutionRecord(action: action, outcome: .blocked(reason)))
        case .failure(.failed(let reason)):
            return (nil, ExecutionRecord(action: action, outcome: .failed(reason)))
        }
    }

    private func decisionForHeldTarget(_ target: EventDeliveryTarget) -> EventDeliveryDecision {
        switch target {
        case .global:
            return EventDeliveryDecision(target: .global, note: "global")
        case .process(let pid):
            return EventDeliveryPolicy.decide(
                configured: true,
                targetPID: pid,
                ownPID: environment.ownPID,
                targetAlive: environment.processAliveProvider(pid)
            )
        }
    }

    private func executeCanvasOperation(
        op: String,
        canvasID: String?,
        title: String?,
        originX: Double?,
        originY: Double?,
        width: Double?,
        height: Double?,
        original: Action
    ) -> ExecutionRecord {
        let handler = annotationHandler
        let hasGeometry = [originX, originY, width, height].contains(where: { $0 != nil })
        let geometryText: String = {
            guard hasGeometry else { return "fullscreen" }
            let ox = originX.map(fmt) ?? "0"
            let oy = originY.map(fmt) ?? "0"
            let w = width.map(fmt) ?? "-"
            let h = height.map(fmt) ?? "-"
            return "origin=(\(ox),\(oy)) size=\(w)x\(h)"
        }()
        let normalizedOp = op.lowercased()
        switch normalizedOp {
        case "create":
            // origin/size 真正用于创建独立画布窗口；未提供几何时保持全屏覆盖层语义。
            guard let descriptor = handler.annotationCreateCanvas(title: title, originX: originX, originY: originY, width: width, height: height, displayID: nil) else {
                let error = handler.annotationCanvasErrorMessage() ?? "创建画布失败（最多 32 个）"
                environment.auditLog("[canvas] create failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let mode = descriptor.hasExplicitGeometry ? "independent-window \(geometryText)" : "fullscreen"
            let message = "canvas create -> id=\(descriptor.id.uuidString) title=\(descriptor.title) index=\(descriptor.index) mode=\(mode)"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "switch":
            guard let canvasID, handler.annotationSwitchCanvas(id: canvasID) else {
                let error = handler.annotationCanvasErrorMessage() ?? "找不到画布：\(canvasID ?? "")"
                environment.auditLog("[canvas] switch failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let current = handler.annotationCurrentCanvas()
            let message = "canvas switch -> id=\(current?.id.uuidString ?? canvasID) title=\(current?.title ?? "") visible=\(current?.isVisible ?? true) geometry=\(Self.describeCanvasGeometry(current))"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "list":
            let list = handler.annotationListCanvases()
            let current = handler.annotationCurrentCanvas()
            let lines = list.map { item -> String in
                let marker = item.id == current?.id ? "*" : " "
                return "\(marker)\(item.index). \(item.title) id=\(item.id.uuidString) annotations=\(item.annotationCount) ink=\(item.inkStrokeCount) visible=\(item.isVisible) geometry=\(Self.describeCanvasGeometry(item))"
            }
            let message = "canvasList count=\(list.count) \(CanvasCollection.maxCanvasCount) max\n" + (lines.isEmpty ? "(无画布)" : lines.joined(separator: "\n"))
            environment.auditLog("[canvas] canvasList count=\(list.count)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "current":
            guard let current = handler.annotationCurrentCanvas() else {
                return ExecutionRecord(action: original, outcome: .failed("当前没有可用画布"))
            }
            let message = "canvas current -> \(current.index). \(current.title) id=\(current.id.uuidString) annotations=\(current.annotationCount) ink=\(current.inkStrokeCount) visible=\(current.isVisible) geometry=\(Self.describeCanvasGeometry(current))"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "update", "resize", "move":
            guard let canvasID, !canvasID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ExecutionRecord(action: original, outcome: .failed("canvas update 需要 canvas_id"))
            }
            guard let descriptor = handler.annotationUpdateCanvas(id: canvasID, originX: originX, originY: originY, width: width, height: height, displayID: nil) else {
                let error = handler.annotationCanvasErrorMessage() ?? "更新画布几何失败：\(canvasID)"
                environment.auditLog("[canvas] update failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let message = "canvas update -> id=\(descriptor.id.uuidString) title=\(descriptor.title) visible=\(descriptor.isVisible) geometry=\(Self.describeCanvasGeometry(descriptor))"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "show", "hide":
            guard let canvasID, !canvasID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ExecutionRecord(action: original, outcome: .failed("canvas \(normalizedOp) 需要 canvas_id"))
            }
            let visible = normalizedOp == "show"
            let existing = handler.annotationListCanvases().first(where: { $0.id.uuidString == canvasID || $0.index == Int(canvasID) || $0.title == canvasID })
            if existing == nil {
                // 交给 handler 做完整解析/报错，但确保伪造/未知目标不会静默成功。
                if !handler.annotationSetCanvasVisible(id: canvasID, visible: visible) {
                    let error = handler.annotationCanvasErrorMessage() ?? "找不到画布：\(canvasID)"
                    environment.auditLog("[canvas] \(normalizedOp) failed: \(error)")
                    return ExecutionRecord(action: original, outcome: .failed(error))
                }
            } else if !handler.annotationSetCanvasVisible(id: canvasID, visible: visible) {
                let error = handler.annotationCanvasErrorMessage() ?? "设置画布可见性失败：\(canvasID)"
                environment.auditLog("[canvas] \(normalizedOp) failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let message = "canvas \(normalizedOp) -> id=\(canvasID) visible=\(visible)"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "clear":
            guard let canvasID else {
                return ExecutionRecord(action: original, outcome: .failed("canvas clear 需要 canvas_id"))
            }
            handler.annotationClearAnnotations(canvasID: canvasID)
            if let error = handler.annotationCanvasErrorMessage() {
                environment.auditLog("[canvas] clear failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let message = "canvas clear -> canvas=\(canvasID)"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        case "delete":
            guard let canvasID, handler.annotationDeleteCanvas(id: canvasID) else {
                let error = handler.annotationCanvasErrorMessage() ?? "找不到画布或不能删除最后一个画布：\(canvasID ?? "")"
                environment.auditLog("[canvas] delete failed: \(error)")
                return ExecutionRecord(action: original, outcome: .failed(error))
            }
            let current = handler.annotationCurrentCanvas()
            let message = "canvas delete -> canvas=\(canvasID) current=\(current?.title ?? "-")"
            environment.auditLog("[canvas] \(message)")
            return ExecutionRecord(action: original, outcome: .executed(message))
        default:
            return ExecutionRecord(action: original, outcome: .failed("不支持的 canvas 操作：\(op)"))
        }
    }

    private static func describeCanvasGeometry(_ descriptor: CanvasDescriptor?) -> String {
        guard let descriptor, let geometry = descriptor.geometry else { return "fullscreen" }
        let display = geometry.displayID.map { " display=\($0)" } ?? ""
        return "origin=(\(Self.fmtNumber(geometry.originX)),\(Self.fmtNumber(geometry.originY))) size=\(Self.fmtNumber(geometry.width))x\(Self.fmtNumber(geometry.height))\(display)"
    }

    private static func fmtNumber(_ value: Double) -> String {
        if value.isFinite, value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    private func executeAnnotationAction(_ mapped: Action, original: Action) -> ExecutionRecord {
        let handler = annotationHandler
        func record(_ outcome: ExecutionOutcome, audit: String) -> ExecutionRecord {
            environment.auditLog("[annotation] \(audit)")
            return ExecutionRecord(action: original, outcome: outcome)
        }
        switch mapped {
        case .drawArrow(let fromX, let fromY, let toX, let toY, let color):
            let item = handler.annotationAddArrow(from: CGPoint(x: fromX, y: fromY), to: CGPoint(x: toX, y: toY), color: color, lineWidth: Annotation.defaultLineWidth, opacity: 1)
            return record(.executed("draw_arrow id=\(item.id.uuidString) 屏幕(\(fmt(fromX)), \(fmt(fromY))) -> (\(fmt(toX)), \(fmt(toY)))"), audit: "draw_arrow id=\(item.id.uuidString)")
        case .drawArrowStyled(let fromX, let fromY, let toX, let toY, let color, let lineWidth, let opacity):
            let item = handler.annotationAddArrow(from: CGPoint(x: fromX, y: fromY), to: CGPoint(x: toX, y: toY), color: color, lineWidth: lineWidth, opacity: opacity)
            return record(.executed("draw_arrow id=\(item.id.uuidString) width=\(fmt(lineWidth)) opacity=\(fmt(opacity))"), audit: "draw_arrow id=\(item.id.uuidString) width=\(fmt(lineWidth)) opacity=\(fmt(opacity))")
        case .drawText(let x, let y, let text, let color, let size):
            let item = handler.annotationAddText(origin: CGPoint(x: x, y: y), text: text, color: color, size: size, background: nil, alignment: "left", opacity: 1)
            return record(.executed("draw_text id=\(item.id.uuidString) 屏幕(\(fmt(x)), \(fmt(y)))"), audit: "draw_text id=\(item.id.uuidString)")
        case .drawTextStyled(let x, let y, let text, let color, let size, let background, let alignment, let opacity):
            let item = handler.annotationAddText(origin: CGPoint(x: x, y: y), text: text, color: color, size: size, background: background, alignment: alignment, opacity: opacity)
            return record(.executed("draw_text id=\(item.id.uuidString) size=\(size) align=\(alignment) opacity=\(fmt(opacity))"), audit: "draw_text id=\(item.id.uuidString) size=\(size) align=\(alignment)")
        case .drawLine(let fromX, let fromY, let toX, let toY, let color, let lineWidth, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .line, points: [CGPoint(x: fromX, y: fromY), CGPoint(x: toX, y: toY)], color: color, lineWidth: lineWidth, opacity: opacity))
            return record(.executed("draw_line id=\(item.id.uuidString)"), audit: "draw_line id=\(item.id.uuidString)")
        case .drawRect(let x, let y, let width, let height, let color, let lineWidth, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .rect, rect: CGRect(x: x, y: y, width: width, height: height), color: color, lineWidth: lineWidth, opacity: opacity))
            return record(.executed("draw_rect id=\(item.id.uuidString) 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"), audit: "draw_rect id=\(item.id.uuidString)")
        case .drawEllipse(let x, let y, let width, let height, let color, let lineWidth, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .ellipse, rect: CGRect(x: x, y: y, width: width, height: height), color: color, lineWidth: lineWidth, opacity: opacity))
            return record(.executed("draw_ellipse id=\(item.id.uuidString) 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height))"), audit: "draw_ellipse id=\(item.id.uuidString)")
        case .drawHighlight(let x, let y, let width, let height, let color, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .highlight, rect: CGRect(x: x, y: y, width: width, height: height), color: color ?? "yellow", opacity: opacity))
            return record(.executed("draw_highlight id=\(item.id.uuidString)"), audit: "draw_highlight id=\(item.id.uuidString)")
        case .drawPath(let points, let color, let lineWidth, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .path, points: points, color: color, lineWidth: lineWidth, opacity: opacity))
            return record(.executed("draw_path id=\(item.id.uuidString) \(points.count) 点"), audit: "draw_path id=\(item.id.uuidString) points=\(points.count)")
        case .drawPlatter(let x, let y, let width, let height, let color, let opacity, let cornerRadius):
            let item = handler.annotationAdd(Annotation(kind: .platter, rect: CGRect(x: x, y: y, width: width, height: height), color: color ?? "black", opacity: opacity, radius: cornerRadius))
            return record(.executed("draw_platter id=\(item.id.uuidString) 屏幕(\(fmt(x)), \(fmt(y))) \(fmt(width))x\(fmt(height)) radius=\(cornerRadius.map(fmt) ?? "auto")"), audit: "draw_platter id=\(item.id.uuidString) radius=\(cornerRadius.map(fmt) ?? "auto")")
        case .drawArc(let centerX, let centerY, let radius, let startDegrees, let endDegrees, let color, let lineWidth, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .arc, points: [CGPoint(x: centerX, y: centerY)], color: color, lineWidth: lineWidth, opacity: opacity, radius: radius, startDegrees: startDegrees, endDegrees: endDegrees))
            return record(.executed("draw_arc id=\(item.id.uuidString) center=(\(fmt(centerX)), \(fmt(centerY))) radius=\(fmt(radius)) \(fmt(startDegrees))°...\(fmt(endDegrees))°"), audit: "draw_arc id=\(item.id.uuidString) radius=\(fmt(radius)) start=\(fmt(startDegrees)) end=\(fmt(endDegrees))")
        case .drawAngle(let vertexX, let vertexY, let degrees, let radius, let color, let lineWidth, let opacity):
            let pointer = environment.pointerLocationProvider()
            let vertex = CGPoint(x: vertexX ?? Double(pointer.x), y: vertexY ?? Double(pointer.y))
            let rayLength = radius ?? 120
            let rad = degrees * .pi / 180
            let first = CGPoint(x: vertex.x + CGFloat(rayLength), y: vertex.y)
            let second = CGPoint(x: vertex.x + CGFloat(rayLength * cos(rad)), y: vertex.y + CGFloat(rayLength * sin(rad)))
            let item = handler.annotationAdd(Annotation(kind: .angle, points: [vertex, first, second], color: color ?? "orange", lineWidth: lineWidth, opacity: opacity, startDegrees: 0, endDegrees: degrees))
            let vertexSource = vertexX != nil && vertexY != nil ? "指定顶点" : "当前指针"
            return record(.executed("draw_angle id=\(item.id.uuidString) vertex=(\(fmt(Double(vertex.x))), \(fmt(Double(vertex.y))))[\(vertexSource)] degrees=\(fmt(degrees)) 本地推断语义"), audit: "draw_angle id=\(item.id.uuidString) degrees=\(fmt(degrees)) vertex=\(vertexSource)")
        case .drawInk(let tool, let gesture, let points, let color, let lineWidth, let opacity, let canvasID):
            let ok = handler.annotationApplyInk(tool: tool, gesture: gesture, points: points, color: color, lineWidth: lineWidth, opacity: opacity, canvasID: canvasID)
            let summary = "draw_ink tool=\(tool) gesture=\(gesture ?? "stroke") points=\(points.count) canvas=\(canvasID ?? "current")"
            if ok {
                return record(.executed(summary), audit: summary)
            }
            return record(.failed("\(summary) 未生效（无选中/可操作笔迹或画布不存在）"), audit: "\(summary) failed")
        case .drawBadge(let x, let y, let number, let color, let size, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .badge, points: [CGPoint(x: x, y: y)], text: number.map(String.init), color: color ?? "red", opacity: opacity, fontSize: size, badgeNumber: number))
            return record(.executed("draw_badge id=\(item.id.uuidString)"), audit: "draw_badge id=\(item.id.uuidString)")
        case .spotlight(let x, let y, let width, let height, let opacity):
            let item = handler.annotationAdd(Annotation(kind: .spotlight, rect: CGRect(x: x, y: y, width: width, height: height), color: "black", opacity: opacity))
            return record(.executed("spotlight id=\(item.id.uuidString)"), audit: "spotlight id=\(item.id.uuidString)")
        case .dimScreen(let x, let y, let width, let height, let opacity):
            let rect: CGRect? = {
                if let x, let y, let width, let height { return CGRect(x: x, y: y, width: width, height: height) }
                return nil
            }()
            let item = handler.annotationAdd(Annotation(kind: .dim, rect: rect, color: "black", opacity: opacity))
            return record(.executed("dim_screen id=\(item.id.uuidString)"), audit: "dim_screen id=\(item.id.uuidString)")
        case .undoAnnotation:
            let ok = handler.annotationUndo()
            return record(.executed("undo_annotation \(ok ? "ok" : "nothing to undo")"), audit: "undo_annotation ok=\(ok)")
        case .redoAnnotation:
            let ok = handler.annotationRedo()
            return record(.executed("redo_annotation \(ok ? "ok" : "nothing to redo")"), audit: "redo_annotation ok=\(ok)")
        case .removeAnnotation(let id):
            let ok = handler.annotationRemove(idString: id)
            if ok {
                return record(.executed("remove_annotation id=\(id)"), audit: "remove_annotation id=\(id) ok=true")
            }
            return record(.failed("未找到批注 id: \(id)"), audit: "remove_annotation id=\(id) ok=false")
        case .clearAnnotations:
            handler.annotationClearAnnotations(canvasID: nil)
            return record(.executed("clear_annotations（仅当前画布）"), audit: "clear_annotations canvas=current")
        case .clearAnnotationsOn(let canvasID):
            handler.annotationClearAnnotations(canvasID: canvasID)
            if let error = handler.annotationCanvasErrorMessage() {
                return record(.failed("clear_annotations canvas=\(canvasID) 失败：\(error)"), audit: "clear_annotations canvas=\(canvasID) failed: \(error)")
            }
            return record(.executed("clear_annotations canvas=\(canvasID)"), audit: "clear_annotations canvas=\(canvasID)")
        case .invertScreen(let x, let y, let width, let height):
            let region: CGRect? = {
                if let x, let y, let width, let height { return CGRect(x: x, y: y, width: width, height: height) }
                return nil
            }()
            let ok = handler.annotationInvert(region: region)
            return record(ok ? .executed("invert_screen") : .failed("反色覆盖层失败（可能缺少屏幕录制权限）"), audit: "invert_screen ok=\(ok)")
        default:
            return ExecutionRecord(action: original, outcome: .failed("非批注动作：\(mapped.name)"))
        }
    }

    private func isMouseDownEvent(_ type: CGEventType) -> Bool {
        type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
    }

    private func isMouseUpEvent(_ type: CGEventType) -> Bool {
        type == .leftMouseUp || type == .rightMouseUp || type == .otherMouseUp
    }

    private func mouseButtonName(for type: CGEventType, fallback: CGMouseButton) -> String {
        switch type {
        case .rightMouseDown, .rightMouseUp: return "right"
        case .otherMouseDown, .otherMouseUp: return "middle"
        case .leftMouseDown, .leftMouseUp: return "left"
        default:
            switch fallback {
            case .right: return "right"
            case .center: return "middle"
            default: return "left"
            }
        }
    }

    @discardableResult
    private func deliverMouse(type: CGEventType, at point: CGPoint, clickState: Int64, button: CGMouseButton = .left) -> Bool {
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return false
        }
        SyntheticEventMarker.tag(event)
        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        // 鼠标类始终走全局事件；坐标已由 CoordinateMapper 按上一轮多屏映射到全局屏幕点。
        environment.deliverer.deliver(event, to: .global)
        return true
    }

    private func postMouse(type: CGEventType, at point: CGPoint, clickState: Int64, button: CGMouseButton = .left) {
        let down = isMouseDownEvent(type)
        let up = isMouseUpEvent(type)
        guard down || up else {
            _ = deliverMouse(type: type, at: point, clickState: clickState, button: button)
            return
        }
        let name = mouseButtonName(for: type, fallback: button)
        eventLock.lock()
        defer { eventLock.unlock() }
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }
        SyntheticEventMarker.tag(event)
        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        // down 发出前登记瞬态按下，up 发出后注销，保证任意线程释放都能补发 up。
        if down { heldRegistry.registerTransientMouse(name) }
        environment.deliverer.deliver(event, to: .global)
        if up { heldRegistry.unregisterTransientMouse(name) }
    }

    @discardableResult
    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags, delivery: EventDeliveryDecision, name: String = "key") -> Bool {
        if environment.cancelProvider() { return false }
        eventLock.lock()
        heldRegistry.registerTransientKey(HeldKeyRecord(
            keyCode: keyCode,
            flags: flags,
            target: delivery.target,
            name: name
        ))
        postKeyDown(keyCode: keyCode, flags: flags, delivery: delivery)
        eventLock.unlock()
        sleepMicroseconds(15_000)
        eventLock.lock()
        postKeyUp(keyCode: keyCode, flags: flags, delivery: delivery)
        heldRegistry.unregisterTransientKey(keyCode: keyCode, target: delivery.target)
        eventLock.unlock()
        return true
    }

    private func postKeyDown(keyCode: CGKeyCode, flags: CGEventFlags, delivery: EventDeliveryDecision) {
        guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true) else {
            return
        }
        SyntheticEventMarker.tag(down)
        down.flags = flags
        environment.deliverer.deliver(down, to: delivery.target)
    }

    private func postKeyUp(keyCode: CGKeyCode, flags: CGEventFlags, delivery: EventDeliveryDecision) {
        guard let up = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) else {
            return
        }
        SyntheticEventMarker.tag(up)
        // 修饰键抬起要清掉自身修饰位，否则 CGEventSource.flagsState 会残留按住状态。
        let releaseMask: CGEventFlags
        switch keyCode {
        case 54, 55: releaseMask = .maskCommand
        case 56, 60: releaseMask = .maskShift
        case 57: releaseMask = .maskAlphaShift
        case 58, 61: releaseMask = .maskAlternate
        case 59, 62: releaseMask = .maskControl
        case 63: releaseMask = .maskSecondaryFn
        default: releaseMask = []
        }
        up.flags = CGEventFlags(rawValue: flags.rawValue & ~releaseMask.rawValue)
        environment.deliverer.deliver(up, to: delivery.target)
    }

    private enum TextInputUnit {
        case key(CGKeyCode)
        case mapped(CGKeyCode, CGEventFlags, String)
        case unicode(String)
    }

    private func textInputUnits(for text: String) -> [TextInputUnit] {
        let segments = TextInputPlanner.segments(for: text)
        var units: [TextInputUnit] = []
        let maxUTF16 = TextInputPlanner.maxUTF16PerEvent

        func flushPending(_ pending: inout String) {
            if !pending.isEmpty {
                units.append(.unicode(pending))
                pending = ""
            }
        }

        for segment in segments {
            switch segment.kind {
            case .key(let keyCode):
                units.append(.key(keyCode))
            case .unicode(let string):
                var pending = ""
                var pendingUTF16 = 0
                for character in string {
                    let scalars = character.unicodeScalars
                    let isSingleASCII = scalars.count == 1 && (scalars.first?.value ?? 128) < 128
                    if isSingleASCII, let resolved = keyboardLayout.resolve(character) {
                        flushPending(&pending)
                        pendingUTF16 = 0
                        // ASCII/URL 字符优先使用真实虚拟键码 + 修饰位，并附带 Unicode 串，
                        // 让 Chrome/Safari 等浏览器按真实按键路径接收（冒号/斜杠等特殊字符也正确）。
                        units.append(.mapped(resolved.keyCode, resolved.flags, String(character)))
                    } else {
                        let charUTF16 = String(character).utf16.count
                        if pendingUTF16 > 0 && pendingUTF16 + charUTF16 > maxUTF16 {
                            flushPending(&pending)
                            pendingUTF16 = 0
                        }
                        pending.append(character)
                        pendingUTF16 += charUTF16
                        if pendingUTF16 >= maxUTF16 {
                            flushPending(&pending)
                            pendingUTF16 = 0
                        }
                    }
                }
                flushPending(&pending)
            }
        }
        return units
    }

    private func postTextKeyPair(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        unicode: String?,
        delivery: EventDeliveryDecision,
        delayUs: UInt32
    ) -> Bool {
        if environment.cancelProvider() { return false }
        guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) else {
            return true
        }
        SyntheticEventMarker.tag(down)
        SyntheticEventMarker.tag(up)
        down.flags = flags
        up.flags = flags
        if let unicode {
            let units = Array(unicode.utf16)
            units.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: base)
                    up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: base)
                }
            }
        }
        eventLock.lock()
        heldRegistry.registerTransientKey(HeldKeyRecord(
            keyCode: keyCode,
            flags: flags,
            target: delivery.target,
            name: "text"
        ))
        environment.deliverer.deliver(down, to: delivery.target)
        eventLock.unlock()
        sleepMicroseconds(delayUs)
        eventLock.lock()
        environment.deliverer.deliver(up, to: delivery.target)
        heldRegistry.unregisterTransientKey(keyCode: keyCode, target: delivery.target)
        eventLock.unlock()
        return true
    }

    @discardableResult
    private func typeText(_ text: String, delivery: EventDeliveryDecision) -> Bool {
        let units = textInputUnits(for: text)
        guard !units.isEmpty else { return true }
        let delayUs = UInt32(max(0.0, min(100.0, config.textEventDelayMs)) * 1000.0)
        for (index, unit) in units.enumerated() {
            if environment.cancelProvider() { return false }
            let completed: Bool
            switch unit {
            case .key(let keyCode):
                completed = postTextKeyPair(keyCode: keyCode, flags: [], unicode: nil, delivery: delivery, delayUs: delayUs)
            case .mapped(let keyCode, let flags, let string):
                completed = postTextKeyPair(keyCode: keyCode, flags: flags, unicode: string, delivery: delivery, delayUs: delayUs)
            case .unicode(let string):
                completed = postTextKeyPair(keyCode: 0, flags: [], unicode: string, delivery: delivery, delayUs: delayUs)
            }
            guard completed else { return false }
            if index < units.count - 1 {
                sleepMicroseconds(delayUs)
            }
        }
        return true
    }

    private func postScroll(dx: Double, dy: Double) {
        let vertical = Int32(max(-100_000, min(100_000, dy)))
        let horizontal = Int32(max(-100_000, min(100_000, dx)))
        guard let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        ) else {
            return
        }
        SyntheticEventMarker.tag(event)
        environment.deliverer.deliver(event, to: .global)
    }
}

/// Esc 两次 / 手动请求停止的控制器。
public final class StopController: @unchecked Sendable {
    /// 停止请求来源（仅用于脱敏审计：只记录枚举名，不记录快捷键/配置/文本）。
    public enum StopSource: String, Sendable {
        case button
        case hotkey
        case menu
        case queueSwitch
        case queueDismiss
        case appQuit
        case escMonitor
        case escPoll
        case hidePanel
        case sendButton
    }

    private let lock = NSLock()
    private var stopRequested = false
    private var lastStopSource: StopSource?
    private var escapeCount = 0
    private var lastEscapeTime: TimeInterval = 0
    private var monitors: [Any] = []
    private var lastPolledEscapeState = false
    /// 当前物理 Esc 按下保持是否已由键盘监听或轮询计过数，避免同一次按键被两条检测路径重复算成双按。
    private var monitorHoldDown = false
    private var pollCountedHold = false
    /// 轮询计数保持的起始时间；`pollCountedHold` 超过同一次按下保持窗口后自动失效，避免 keyUp 丢失时吞掉下一次 Esc。
    private var pollCountedAt: TimeInterval = 0
    private let pollHoldDedupWindow: TimeInterval = 1.5
    private var installedGlobalMonitor = false
    private var installedLocalMonitor = false
    private var skippedGlobalMonitorForAuthorization = false
    private let ownPID = Int64(getpid())
    private let escapeKeyStateProvider: (CGKeyCode) -> Bool
    private let clock: () -> TimeInterval

    /// `escapeKeyStateProvider` / `clock` 仅用于离线自测注入按键状态与时间；生产默认读取系统组合会话状态与当前时间。
    public init(
        escapeKeyStateProvider: @escaping (CGKeyCode) -> Bool = { key in
            CGEventSource.keyState(.combinedSessionState, key: key)
        },
        clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.escapeKeyStateProvider = escapeKeyStateProvider
        self.clock = clock
    }

    /// 最近一次实际触发停止的来源；`reset()` 后清空。仅含枚举名，无敏感信息。
    public var stopSource: StopSource? {
        lock.lock()
        defer { lock.unlock() }
        return lastStopSource
    }

    /// 自测/审计：是否实际安装了全局 keyDown monitor。
    public var hasGlobalMonitor: Bool {
        lock.lock()
        defer { lock.unlock() }
        return installedGlobalMonitor
    }

    /// 自测/审计：是否因为未授权而跳过全局 keyDown monitor（仍保留本地 monitor + keyState 轮询兜底）。
    public var didSkipGlobalMonitorForAuthorization: Bool {
        lock.lock()
        defer { lock.unlock() }
        return skippedGlobalMonitorForAuthorization
    }

    public var hasLocalMonitor: Bool {
        lock.lock()
        defer { lock.unlock() }
        return installedLocalMonitor
    }

    public func reset() {
        lock.lock()
        stopRequested = false
        lastStopSource = nil
        escapeCount = 0
        lastEscapeTime = 0
        lastPolledEscapeState = false
        monitorHoldDown = false
        pollCountedHold = false
        pollCountedAt = 0
        lock.unlock()
    }

    /// 请求停止并记录来源。返回 `true` 表示本次调用新触发了停止（用于审计去重）。
    @discardableResult
    public func requestStop(source: StopSource = .button) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasRequested = stopRequested
        stopRequested = true
        if !wasRequested {
            lastStopSource = source
        }
        return !wasRequested
    }

    public var shouldStop: Bool {
        pollEscapeIfNeeded()
        lock.lock()
        let value = stopRequested
        lock.unlock()
        return value
    }

    /// 安装 Esc 双按监听。
    /// - 本地 monitor 只监听本应用事件，不触发 TCC，始终安装；
    /// - 全局 keyDown monitor 需要输入监控/辅助功能，未授权时直接跳过（避免启动时反复弹 TCC），
    ///   停止仍由 `shouldStop` 的 `CGEventSource.keyState` 轮询兜底。
    public func installMonitors(
        globalAuthorizationProvider: () -> Bool = { SystemInputAuthorization.isAuthorizedForGlobalInput }
    ) {
        lock.lock()
        let alreadyInstalled = !monitors.isEmpty
        lock.unlock()
        if alreadyInstalled { return }
        let handler: (NSEvent?) -> Void = { [weak self] event in
            guard let event else { return }
            if event.type == .keyUp {
                self?.handleEscapeReleaseForTesting(event)
            } else {
                self?.handleEscapeEventForTesting(event)
            }
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp], handler: { event in
            handler(event)
            return event
        }) {
            lock.lock()
            monitors.append(local)
            installedLocalMonitor = true
            lock.unlock()
        }
        guard globalAuthorizationProvider() else {
            lock.lock()
            skippedGlobalMonitorForAuthorization = true
            lock.unlock()
            return
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp], handler: { event in handler(event) }) {
            lock.lock()
            monitors.append(global)
            installedGlobalMonitor = true
            lock.unlock()
        }
    }

    /// 仅当事件是真实物理 Esc keyDown 时记一次；忽略本 App 合成事件（带标记 / privateState / 非 HID）
    /// 以及长按自动重复的 keyDown（`isARepeat`）。
    @discardableResult
    public func handleEscapeEventForTesting(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 53, !event.isARepeat else { return false }
        guard SyntheticEventMarker.isPhysicalNSEvent(event, ownPID: ownPID) else { return false }
        noteMonitorEscapeDown()
        return true
    }

    /// 物理 Esc keyUp：结束当前按下保持状态，供下一次独立按键计数（不直接改变停止状态）。
    @discardableResult
    public func handleEscapeReleaseForTesting(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyUp, event.keyCode == 53 else { return false }
        guard SyntheticEventMarker.isPhysicalNSEvent(event, ownPID: ownPID) else { return false }
        lock.lock()
        monitorHoldDown = false
        pollCountedHold = false
        pollCountedAt = 0
        // keyUp 后系统 keyState 可能仍滞后一拍为 true；记为已按下避免轮询把同一次保持误判成新的边沿。
        lastPolledEscapeState = true
        lock.unlock()
        return true
    }

    public func removeMonitors() {
        // 清理监听期间遗留的保持状态，并把轮询边沿同步到当前实际按键状态（按键仍按住时不误计新按下）。
        let pressedNow = escapeKeyStateProvider(53)
        lock.lock()
        let current = monitors
        monitors.removeAll()
        installedGlobalMonitor = false
        installedLocalMonitor = false
        skippedGlobalMonitorForAuthorization = false
        monitorHoldDown = false
        pollCountedHold = false
        pollCountedAt = 0
        lastPolledEscapeState = pressedNow
        lock.unlock()
        for monitor in current {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// 直接记录一次 Esc 按下（供测试/旧调用）；事件监听路径还会按“单次按下保持”去重。
    public func recordEscape() {
        let now = clock()
        lock.lock()
        noteEscapeLocked(now: now, source: .escMonitor)
        lock.unlock()
    }

    private func noteMonitorEscapeDown() {
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        monitorHoldDown = true
        if pollCountedHold {
            if now - pollCountedAt <= pollHoldDedupWindow {
                // 轮询已经先看到了同一次按下：不能再算第二次。
                return
            }
            // 轮询留下的保持已超过窗口（keyUp 丢失/轮询被抑制）：本次 keyDown 视为新的独立按下。
            pollCountedHold = false
            pollCountedAt = 0
        }
        noteEscapeLocked(now: now, source: .escMonitor)
    }

    private func noteEscapeLocked(now: TimeInterval, source: StopSource) {
        if now - lastEscapeTime <= 1.5 {
            escapeCount += 1
        } else {
            escapeCount = 1
        }
        lastEscapeTime = now
        if escapeCount >= 2 && !stopRequested {
            stopRequested = true
            lastStopSource = source
        }
    }

    private func pollEscapeIfNeeded() {
        // 本 App 正在注入键鼠事件时跳过采样，避免合成 Esc/修饰键被当成用户紧急停止。
        guard !SyntheticInputActivity.shared.isActiveOrRecent() else { return }
        let pressed = escapeKeyStateProvider(53)
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        if pressed && !lastPolledEscapeState {
            // 键盘监听已经先计过这次按下（keyDown 事件），轮询看到的只是同一次保持。
            if !monitorHoldDown && !pollCountedHold {
                noteEscapeLocked(now: now, source: .escPoll)
                pollCountedHold = true
                pollCountedAt = now
            }
        }
        if !pressed {
            // 物理松开：允许下一次独立按键计数；同时清理可能缺失 keyUp 事件时遗留的监听按住状态。
            monitorHoldDown = false
            pollCountedHold = false
            pollCountedAt = 0
        }
        lastPolledEscapeState = pressed
    }
}
