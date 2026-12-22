import Foundation
import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 一块在线显示器的几何与标识信息。
/// 坐标统一使用 CoreGraphics 全局“屏幕点”坐标（左上角为原点，可含负坐标）。
public struct DisplayInfo: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let uuid: String
    /// CG 全局坐标（点，左上原点）。
    public let bounds: CGRect
    /// 显示器原生像素宽（Retina 2x 时通常是点宽的两倍）。
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// pixelWidth / bounds.width（1x 或 2x 等）。
    public let scale: CGFloat
    public let isMain: Bool

    public init(
        displayID: CGDirectDisplayID,
        uuid: String,
        bounds: CGRect,
        pixelWidth: Int,
        pixelHeight: Int,
        scale: CGFloat,
        isMain: Bool
    ) {
        self.displayID = displayID
        self.uuid = uuid
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.isMain = isMain
    }

    public var displayOrigin: CGPoint { bounds.origin }
    public var displaySize: CGSize { bounds.size }
}

/// 显示器选择策略：跟随鼠标 / 指定 displayUUID / 主显示器。
public enum DisplaySelectionMode: String, Codable, CaseIterable, Sendable {
    case followMouse = "follow_mouse"
    case specific = "specific"
    case main = "main"

    public var displayName: String {
        switch self {
        case .followMouse: return "跟随鼠标"
        case .specific: return "指定显示器"
        case .main: return "主显示器"
        }
    }
}

/// 一次抓屏的显示器/光标选择请求。默认值 = 跟随鼠标 + 截图包含光标。
public struct DisplaySelectionRequest: Equatable, Sendable {
    public var mode: DisplaySelectionMode
    public var displayUUID: String
    /// 截图是否包含系统光标（SCStreamConfiguration.showsCursor）。
    public var showsCursor: Bool

    public init(
        mode: DisplaySelectionMode = .followMouse,
        displayUUID: String = "",
        showsCursor: Bool = true
    ) {
        self.mode = mode
        self.displayUUID = displayUUID
        self.showsCursor = showsCursor
    }

    /// 从本地设置构造（不改写用户配置；缺字段用默认值）。
    public static func fromSettings(_ settings: SkydiveRESettings = SettingsStore().settings) -> DisplaySelectionRequest {
        DisplaySelectionRequest(
            mode: settings.displaySelectionMode,
            displayUUID: settings.displayUUID,
            showsCursor: settings.compositeVideoCursor
        )
    }
}

/// 纯函数显示器选择器（可离线注入 fake displays 测试）。
public enum DisplaySelector {
    /// 判断 point 是否落在显示器 bounds 内（含边界，支持负坐标）。
    public static func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        return point.x >= bounds.minX && point.x <= bounds.maxX
            && point.y >= bounds.minY && point.y <= bounds.maxY
    }

    /// 返回包含该全局点的显示器（多屏重叠时取第一个）。
    public static func displayID(containing point: CGPoint, in displays: [DisplayInfo]) -> CGDirectDisplayID? {
        displays.first(where: { contains(point, in: $0.bounds) })?.displayID
    }

    public static func mainDisplay(in displays: [DisplayInfo], mainDisplayID: CGDirectDisplayID) -> DisplayInfo? {
        displays.first(where: { $0.isMain })
            ?? displays.first(where: { $0.displayID == mainDisplayID })
            ?? displays.first
    }

    /// 核心选择策略（无状态、可测）：
    /// - 仅 1 块屏：保留单屏语义，直接返回该屏；
    /// - main：主显示器（CGMainDisplayID 标记），找不到则首个；
    /// - specific：按 UUID（大小写不敏感）或 displayID 字符串匹配，找不到/为空回退主显示器；
    /// - followMouse：鼠标全局点所在显示器；不在任何屏（间隙）时回退主显示器。
    public static func resolve(
        displays: [DisplayInfo],
        request: DisplaySelectionRequest,
        pointer: CGPoint,
        mainDisplayID: CGDirectDisplayID
    ) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        if displays.count == 1 { return displays[0] }
        switch request.mode {
        case .main:
            return mainDisplay(in: displays, mainDisplayID: mainDisplayID)
        case .specific:
            let wanted = request.displayUUID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !wanted.isEmpty {
                if let match = displays.first(where: { $0.uuid.caseInsensitiveCompare(wanted) == .orderedSame }) {
                    return match
                }
                if let id = CGDirectDisplayID(wanted), let match = displays.first(where: { $0.displayID == id }) {
                    return match
                }
            }
            return mainDisplay(in: displays, mainDisplayID: mainDisplayID)
        case .followMouse:
            if let hit = displays.first(where: { contains(pointer, in: $0.bounds) }) {
                return hit
            }
            return mainDisplay(in: displays, mainDisplayID: mainDisplayID)
        }
    }

    /// 区域截图选择显示器：优先包含区域中心的屏，其次交集面积最大的屏，最后用 fallback。
    public static func resolveForRegion(
        displays: [DisplayInfo],
        region: CGRect,
        fallback: DisplayInfo?
    ) -> DisplayInfo? {
        guard !displays.isEmpty else { return fallback }
        if displays.count == 1 { return displays[0] }
        let center = CGPoint(x: region.midX, y: region.midY)
        if let hit = displays.first(where: { contains(center, in: $0.bounds) }) {
            return hit
        }
        var best: (display: DisplayInfo, area: CGFloat)?
        for display in displays {
            let inter = display.bounds.intersection(region)
            guard !inter.isNull else { continue }
            let area = max(0, inter.width) * max(0, inter.height)
            if area > 0, best == nil || area > best!.area {
                best = (display, area)
            }
        }
        return best?.display ?? fallback ?? displays.first
    }
}

/// 选择去抖器：防止鼠标刚好跨屏时在多轮抓屏之间来回抖动。
/// 确定行为：
/// - 首次调用立即采用当前策略结果；
/// - `followMouse` 下指针刚进入另一块屏时，保持原显示器，直到候选屏持续稳定 `debounceSeconds`（默认 0.25s）；
/// - 原显示器离线时立即切换；非 `followMouse` 模式（main/specific）立即切换。
public struct DisplaySelectionStabilizer: Sendable {
    public let debounceSeconds: TimeInterval
    private var lastDisplayID: CGDirectDisplayID?
    private var lastResolvedAt: Date?
    private var pendingDisplayID: CGDirectDisplayID?
    private var pendingSince: Date?

    public init(debounceSeconds: TimeInterval = 0.25) {
        self.debounceSeconds = max(0, debounceSeconds)
    }

    public mutating func reset() {
        lastDisplayID = nil
        lastResolvedAt = nil
        pendingDisplayID = nil
        pendingSince = nil
    }

    public mutating func resolve(
        displays: [DisplayInfo],
        request: DisplaySelectionRequest,
        pointer: CGPoint,
        mainDisplayID: CGDirectDisplayID,
        now: Date = Date()
    ) -> DisplayInfo? {
        guard let candidate = DisplaySelector.resolve(
            displays: displays,
            request: request,
            pointer: pointer,
            mainDisplayID: mainDisplayID
        ) else {
            reset()
            return nil
        }
        defer { lastResolvedAt = now }
        guard let currentID = lastDisplayID else {
            lastDisplayID = candidate.displayID
            lastResolvedAt = now
            pendingDisplayID = nil
            pendingSince = nil
            return candidate
        }
        if candidate.displayID == currentID {
            pendingDisplayID = nil
            pendingSince = nil
            return candidate
        }
        let currentStillOnline = displays.first(where: { $0.displayID == currentID })
        let idleSeconds = lastResolvedAt.map { now.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        let staleSelection = idleSeconds > max(debounceSeconds * 4, 1.0)
        if request.mode != .followMouse || currentStillOnline == nil || debounceSeconds <= 0 || staleSelection {
            lastDisplayID = candidate.displayID
            pendingDisplayID = nil
            pendingSince = nil
            return candidate
        }
        if pendingDisplayID == candidate.displayID, let since = pendingSince {
            if now.timeIntervalSince(since) >= debounceSeconds {
                lastDisplayID = candidate.displayID
                pendingDisplayID = nil
                pendingSince = nil
                return candidate
            }
        } else {
            pendingDisplayID = candidate.displayID
            pendingSince = now
        }
        return currentStillOnline ?? candidate
    }
}

public struct CapturedImage: Sendable {
    public let jpegData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let originalWidth: Int
    public let originalHeight: Int
    public let displayID: CGDirectDisplayID
    /// 被抓取显示器的 CG 全局坐标（点，左上原点）。
    public let displayBounds: CGRect
    public let capturedAt: Date
    public let fingerprint: FrameFingerprint
    /// 显示器稳定 UUID。
    public let displayUUID: String
    /// 该显示器缩放倍率（Retina 通常 2.0）。
    public let displayScale: CGFloat
    /// 显示器原生像素尺寸（与 originalWidth/originalHeight 在整屏抓取时一致）。
    public let displayPixelWidth: Int
    public let displayPixelHeight: Int
    /// 抓屏瞬间的光标全局位置（CG 点）。
    public let cursorLocation: CGPoint?
    /// 光标所在显示器 ID（若有）。
    public let cursorDisplayID: CGDirectDisplayID?
    /// 光标是否在当前抓取的显示器上。
    public let cursorOnSelectedDisplay: Bool

    public init(
        jpegData: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        originalWidth: Int,
        originalHeight: Int,
        displayID: CGDirectDisplayID,
        displayBounds: CGRect,
        capturedAt: Date,
        fingerprint: FrameFingerprint? = nil,
        displayUUID: String = "",
        displayScale: CGFloat = 1,
        displayPixelWidth: Int? = nil,
        displayPixelHeight: Int? = nil,
        cursorLocation: CGPoint? = nil,
        cursorDisplayID: CGDirectDisplayID? = nil,
        cursorOnSelectedDisplay: Bool = false
    ) {
        self.jpegData = jpegData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.originalWidth = originalWidth
        self.originalHeight = originalHeight
        self.displayID = displayID
        self.displayBounds = displayBounds
        self.capturedAt = capturedAt
        self.fingerprint = fingerprint ?? FrameFingerprint(width: pixelWidth, height: pixelHeight, grid: [], gridSize: 0)
        self.displayUUID = displayUUID
        self.displayScale = displayScale
        self.displayPixelWidth = displayPixelWidth ?? originalWidth
        self.displayPixelHeight = displayPixelHeight ?? originalHeight
        self.cursorLocation = cursorLocation
        self.cursorDisplayID = cursorDisplayID
        self.cursorOnSelectedDisplay = cursorOnSelectedDisplay
    }

    public var displayOrigin: CGPoint { displayBounds.origin }
    public var displaySize: CGSize { displayBounds.size }
    public var scale: CGFloat { displayScale }

    /// 供状态/审计/提示词使用的简短标签。
    public var displayLabel: String {
        "displayID=\(displayID) uuid=\(displayUUID.isEmpty ? "-" : String(displayUUID.prefix(8))) origin=(\(ScreenshotContext.fmt(displayBounds.minX)),\(ScreenshotContext.fmt(displayBounds.minY))) size=\(ScreenshotContext.fmt(displayBounds.width))x\(ScreenshotContext.fmt(displayBounds.height)) scale=\(ScreenshotContext.fmt(displayScale))x"
    }
}

/// 抓屏结果别名：带 displayID/displayOrigin/displaySize/scale/pixelWidth/pixelHeight 等元数据。
public typealias ScreenshotResult = CapturedImage

/// 发给模型/审计的当前抓屏上下文（含显示器几何、坐标映射规则、光标位置）。
public struct ScreenshotContext: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let displayUUID: String
    public let isMain: Bool
    public let displayOrigin: CGPoint
    public let displaySize: CGSize
    public let scale: CGFloat
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let imageWidth: Int
    public let imageHeight: Int
    public let cursorLocation: CGPoint?
    public let cursorDisplayID: CGDirectDisplayID?
    public let cursorOnSelectedDisplay: Bool
    public let displays: [DisplayInfo]

    public init(captured: CapturedImage, displays: [DisplayInfo] = []) {
        let matched = displays.first(where: { $0.displayID == captured.displayID })
        self.displayID = captured.displayID
        self.displayUUID = captured.displayUUID.isEmpty ? (matched?.uuid ?? "") : captured.displayUUID
        self.isMain = matched?.isMain ?? (captured.displayID == CGMainDisplayID())
        self.displayOrigin = captured.displayBounds.origin
        self.displaySize = captured.displayBounds.size
        self.scale = captured.displayScale
        self.pixelWidth = captured.displayPixelWidth
        self.pixelHeight = captured.displayPixelHeight
        self.imageWidth = captured.pixelWidth
        self.imageHeight = captured.pixelHeight
        self.cursorLocation = captured.cursorLocation
        self.cursorDisplayID = captured.cursorDisplayID
        self.cursorOnSelectedDisplay = captured.cursorOnSelectedDisplay
        self.displays = displays
    }

    public static func fmt(_ value: CGFloat) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    public static func fmt(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    public static func summary(_ display: DisplayInfo) -> String {
        let role = display.isMain ? "主屏" : "副屏"
        let b = display.bounds
        return "\(role) id=\(display.displayID) uuid=\(display.uuid) origin=(\(fmt(b.minX)),\(fmt(b.minY))) size=\(fmt(b.width))x\(fmt(b.height)) scale=\(fmt(display.scale))x pixel=\(display.pixelWidth)x\(display.pixelHeight)"
    }

    /// 给模型看的显示器/坐标/光标说明；字段完整且与 CoordinateMapper 的映射一致。
    public var promptText: String {
        var lines: [String] = []
        let role = isMain ? "主显示器" : "副显示器"
        lines.append("当前抓取显示器：\(role)（displayID=\(displayID), uuid=\(displayUUID.isEmpty ? "-" : displayUUID), 在线显示器数=\(max(displays.count, 1))）。")
        lines.append("模型坐标画布（唯一基准）：本轮截图实际像素 \(imageWidth)x\(imageHeight)（宽 \(imageWidth)，高 \(imageHeight)）。动作中的 x/y 一律按这张图左上角为 (0,0) 读取，x 范围 0..\(imageWidth)，y 范围 0..\(imageHeight)；不要使用显示器逻辑点尺寸、原生像素或缩放倍率来换算坐标，也不要自行把坐标乘缩放倍率。")
        lines.append("坐标映射规则（程序自动完成，模型只需输出截图坐标）：当前显示器 CG 屏幕点范围 origin=(\(Self.fmt(displayOrigin.x)), \(Self.fmt(displayOrigin.y)))，size=\(Self.fmt(displaySize.width))x\(Self.fmt(displaySize.height)) 点（显示器原生像素 \(pixelWidth)x\(pixelHeight)，缩放倍率 \(Self.fmt(scale))x；这些仅用于标识显示器，不是模型坐标空间）。执行前程序按 global_x = \(Self.fmt(displayOrigin.x)) + x * \(Self.fmt(displaySize.width)) / \(imageWidth)，global_y = \(Self.fmt(displayOrigin.y)) + y * \(Self.fmt(displaySize.height)) / \(imageHeight) 自动换算全局屏幕点；模型只需输出截图坐标，不要直接输出全局坐标。")
        if let cursor = cursorLocation {
            let onSelected = cursorOnSelectedDisplay
            var cursorLine = "光标全局位置（CG 点）：(\(Self.fmt(cursor.x)), \(Self.fmt(cursor.y)))，\(onSelected ? "在当前抓取显示器上" : "不在当前抓取显示器上")"
            if let cid = cursorDisplayID {
                if let d = displays.first(where: { $0.displayID == cid }) {
                    cursorLine += "（所在显示器：id=\(d.displayID), uuid=\(d.uuid), 全局范围 origin=(\(Self.fmt(d.bounds.minX)),\(Self.fmt(d.bounds.minY))) size=\(Self.fmt(d.bounds.width))x\(Self.fmt(d.bounds.height))）"
                } else {
                    cursorLine += "（所在显示器 id=\(cid)）"
                }
            }
            lines.append(cursorLine + "。")
        } else {
            lines.append("光标位置：本轮未取到光标位置。")
        }
        if displays.count > 1 {
            lines.append("所有在线显示器：" + displays.map { Self.summary($0) }.joined(separator: "；"))
        }
        return lines.joined(separator: "\n")
    }
}

public enum CaptureError: Error, LocalizedError {
    case permissionDenied
    case noDisplay
    case shareableContentFailed(String)
    case screenshotFailed(String)
    case encodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得屏幕录制权限。请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选本应用/SkydiveRE.app（或终端），然后重新运行。"
        case .noDisplay:
            return "没有找到可采集的显示器"
        case .shareableContentFailed(let detail):
            return "ScreenCaptureKit 枚举屏幕失败: \(detail)"
        case .screenshotFailed(let detail):
            return "屏幕截图失败: \(detail)"
        case .encodeFailed(let detail):
            return "截图缩放/JPEG 编码失败: \(detail)"
        }
    }
}

public enum ScreenCaptureService {
    private static let selectionLock = NSLock()
    private static var selectionStabilizer = DisplaySelectionStabilizer(debounceSeconds: 0.25)
    private static var lastSelectionKey = ""

    /// 屏幕录制权限预检（不会弹窗）。
    public static func preflightPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// 请求屏幕录制权限（系统可能弹窗，最多调用一次即可）。
    public static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// 显示器稳定 UUID（CGDisplayCreateUUIDFromDisplayID；失败时退化为 display-<id>）。
    public static func displayUUID(for displayID: CGDirectDisplayID) -> String {
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return (CFUUIDCreateString(kCFAllocatorDefault, cfUUID) as String) ?? "display-\(displayID)"
        }
        return "display-\(displayID)"
    }

    /// 单块显示器信息（即使离线也能构造几何）。
    public static func displayInfo(for displayID: CGDirectDisplayID) -> DisplayInfo {
        let bounds = CGDisplayBounds(displayID)
        let mode = CGDisplayCopyDisplayMode(displayID)
        let pxW = mode?.pixelWidth ?? CGDisplayPixelsWide(displayID)
        let pxH = mode?.pixelHeight ?? CGDisplayPixelsHigh(displayID)
        let pointWidth = bounds.width > 0 ? bounds.width : CGFloat(max(1, pxW))
        let scale: CGFloat = pxW > 0 ? CGFloat(pxW) / max(1, pointWidth) : 1
        return DisplayInfo(
            displayID: displayID,
            uuid: displayUUID(for: displayID),
            bounds: bounds,
            pixelWidth: pxW,
            pixelHeight: pxH,
            scale: scale,
            isMain: displayID == CGMainDisplayID()
        )
    }

    /// 枚举所有在线显示器（CGGetOnlineDisplayList），按系统顺序返回。
    public static func onlineDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else {
            return []
        }
        return ids.prefix(Int(count)).map { displayInfo(for: $0) }
    }

    /// 当前光标全局位置（CG 屏幕点，左上原点）。
    public static func pointerLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// 按设置/请求解析当前活动显示器；内部经过去抖器避免跨屏抖动。
    public static func resolveDisplay(
        request: DisplaySelectionRequest? = nil,
        displays: [DisplayInfo]? = nil,
        pointer: CGPoint? = nil,
        now: Date = Date()
    ) -> DisplayInfo? {
        let all = displays ?? onlineDisplays()
        guard !all.isEmpty else { return nil }
        let effective = request ?? DisplaySelectionRequest.fromSettings()
        let point = pointer ?? pointerLocation()
        selectionLock.lock()
        defer { selectionLock.unlock() }
        let key = "\(effective.mode.rawValue)|\(effective.displayUUID)|\(effective.showsCursor)"
        if key != lastSelectionKey {
            selectionStabilizer.reset()
            lastSelectionKey = key
        }
        return selectionStabilizer.resolve(
            displays: all,
            request: effective,
            pointer: point,
            mainDisplayID: mainDisplayID(),
            now: now
        )
    }

    /// 主显示器 ID（硬件主屏，CGMainDisplayID）。
    public static func mainDisplayID() -> CGDirectDisplayID {
        CGMainDisplayID()
    }

    private static func ensurePermission(requestPermissionIfNeeded: Bool) throws {
        if !preflightPermission() {
            if requestPermissionIfNeeded {
                _ = requestPermission()
            }
            throw CaptureError.permissionDenied
        }
    }

    private static func fetchShareableContent() async throws -> SCShareableContent {
        try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
                if let error {
                    continuation.resume(throwing: CaptureError.shareableContentFailed(error.localizedDescription))
                } else if let content {
                    continuation.resume(returning: content)
                } else {
                    continuation.resume(throwing: CaptureError.shareableContentFailed("返回空内容"))
                }
            }
        }
    }

    private static func chooseShareableDisplay(
        from content: SCShareableContent,
        preferredID: CGDirectDisplayID?
    ) -> SCDisplay {
        if let preferredID, let match = content.displays.first(where: { $0.displayID == preferredID }) {
            return match
        }
        let mainID = mainDisplayID()
        if let main = content.displays.first(where: { $0.displayID == mainID }) {
            return main
        }
        return content.displays[0]
    }

    private static func captureScreenshot(
        content: SCShareableContent,
        displayID: CGDirectDisplayID,
        showsCursor: Bool
    ) async throws -> CGImage {
        let display = chooseShareableDisplay(from: content, preferredID: displayID)
        // 排除本应用自身窗口（若当前进程有 bundle id）；SKYDIVE_CAPTURE_INCLUDE_SELF=1 仅用于 UI 自查截图。
        let includeSelf = ProcessInfo.processInfo.environment["SKYDIVE_CAPTURE_INCLUDE_SELF"] == "1"
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownApps = includeSelf ? [] : content.applications.filter { app in
            guard let ownBundleID else { return false }
            return app.bundleIdentifier == ownBundleID
        }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.showsCursor = showsCursor
        config.capturesAudio = false
        config.queueDepth = 2

        let cgImage: CGImage = try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let error {
                    continuation.resume(throwing: CaptureError.screenshotFailed(error.localizedDescription))
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: CaptureError.screenshotFailed("返回空图像"))
                }
            }
        }
        return cgImage
    }

    /// 抓取选中显示器原始 CGImage（用于区域截图、录制、反色覆盖层）。
    /// 选择策略默认读本地设置（跟随鼠标 / 指定 UUID / 主显示器），单屏时保持原语义。
    public static func captureFullCGImage(
        requestPermissionIfNeeded: Bool = false,
        request: DisplaySelectionRequest? = nil,
        pointer: CGPoint? = nil,
        now: Date = Date(),
        forcedDisplay: DisplayInfo? = nil
    ) async throws -> (image: CGImage, displayID: CGDirectDisplayID, bounds: CGRect, display: DisplayInfo, cursor: CGPoint, displays: [DisplayInfo]) {
        try ensurePermission(requestPermissionIfNeeded: requestPermissionIfNeeded)
        let content = try await fetchShareableContent()
        guard !content.displays.isEmpty else { throw CaptureError.noDisplay }

        let effective = request ?? DisplaySelectionRequest.fromSettings()
        let cursorPoint = pointer ?? pointerLocation()
        let displays = onlineDisplays()
        let resolved = forcedDisplay
            ?? resolveDisplay(request: effective, displays: displays, pointer: cursorPoint, now: now)
            ?? displays.first
        let targetID: CGDirectDisplayID
        let info: DisplayInfo
        if let resolved, let sc = content.displays.first(where: { $0.displayID == resolved.displayID }) {
            targetID = sc.displayID
            info = resolved
        } else {
            let sc = chooseShareableDisplay(from: content, preferredID: resolved?.displayID)
            targetID = sc.displayID
            info = displays.first(where: { $0.displayID == targetID }) ?? displayInfo(for: targetID)
        }
        let image = try await captureScreenshot(content: content, displayID: targetID, showsCursor: effective.showsCursor)
        return (image, targetID, info.bounds, info, cursorPoint, displays)
    }

    /// 从后台线程同步获取选中显示器的一帧原始 CGImage（供覆盖层/录制器使用）；失败返回 nil。
    public static func captureFullCGImageSync(
        timeout: TimeInterval = 5,
        request: DisplaySelectionRequest? = nil
    ) -> (image: CGImage, displayID: CGDirectDisplayID, bounds: CGRect)? {
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var value: (image: CGImage, displayID: CGDirectDisplayID, bounds: CGRect)?
        }
        let box = Box()
        Task.detached {
            if let full = try? await ScreenCaptureService.captureFullCGImage(
                requestPermissionIfNeeded: false,
                request: request
            ) {
                box.value = (image: full.image, displayID: full.displayID, bounds: full.bounds)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + max(0.1, timeout))
        return box.value
    }

    /// 纯计算：把 CG 全局区域映射为目标显示器图像内的像素矩形（左上原点）。
    public static func cropPixelRect(
        region: CGRect,
        displayBounds: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        let clipped = region.intersection(displayBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        let scaleX = CGFloat(imageWidth) / max(1, displayBounds.width)
        let scaleY = CGFloat(imageHeight) / max(1, displayBounds.height)
        let pixelRect = CGRect(
            x: (clipped.minX - displayBounds.minX) * scaleX,
            y: (clipped.minY - displayBounds.minY) * scaleY,
            width: clipped.width * scaleX,
            height: clipped.height * scaleY
        ).integral
        let boundsRect = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let safe = pixelRect.intersection(boundsRect)
        guard !safe.isNull, safe.width >= 1, safe.height >= 1 else { return nil }
        return safe
    }

    /// 按屏幕坐标裁剪出区域（CG 全局顶部左原点）。区域会被裁剪到当前显示器范围。
    public static func cropCGImage(_ image: CGImage, displayBounds: CGRect, region: CGRect) -> CGImage? {
        guard let safe = cropPixelRect(
            region: region,
            displayBounds: displayBounds,
            imageWidth: image.width,
            imageHeight: image.height
        ) else { return nil }
        return image.cropping(to: safe)
    }

    /// 抓取选中显示器一帧 -> 缩放（最长边 maxLongEdge）-> JPEG，附带显示器/光标元数据。
    public static func captureJPEG(
        maxLongEdge: Int = 1280,
        jpegQuality: Double = 0.7,
        requestPermissionIfNeeded: Bool = false,
        request: DisplaySelectionRequest? = nil,
        pointer: CGPoint? = nil,
        now: Date = Date()
    ) async throws -> CapturedImage {
        let full = try await captureFullCGImage(
            requestPermissionIfNeeded: requestPermissionIfNeeded,
            request: request,
            pointer: pointer,
            now: now
        )
        let cgImage = full.image
        let encoded = try encodeJPEG(cgImage: cgImage, maxLongEdge: maxLongEdge, quality: jpegQuality)
        let fingerprint = FrameFingerprint.compute(from: cgImage)
        let cursorDisplayID = DisplaySelector.displayID(containing: full.cursor, in: full.displays)
        return CapturedImage(
            jpegData: encoded.data,
            pixelWidth: encoded.width,
            pixelHeight: encoded.height,
            originalWidth: cgImage.width,
            originalHeight: cgImage.height,
            displayID: full.displayID,
            displayBounds: full.bounds,
            capturedAt: Date(),
            fingerprint: fingerprint,
            displayUUID: full.display.uuid,
            displayScale: full.display.scale,
            displayPixelWidth: full.display.pixelWidth,
            displayPixelHeight: full.display.pixelHeight,
            cursorLocation: full.cursor,
            cursorDisplayID: cursorDisplayID,
            cursorOnSelectedDisplay: cursorDisplayID == full.displayID
        )
    }

    /// 抓取屏幕指定区域（使用 CG 全局坐标，左上角原点）并编码为 JPEG。
    /// 自动选择包含该区域的显示器（跨屏时按区域中心/最大交集挑屏），不固定主屏。
    public static func captureRegionJPEG(
        region: CGRect,
        maxLongEdge: Int = 1280,
        jpegQuality: Double = 0.7,
        requestPermissionIfNeeded: Bool = false,
        request: DisplaySelectionRequest? = nil
    ) async throws -> CapturedImage {
        let effective = request ?? DisplaySelectionRequest.fromSettings()
        let displays = onlineDisplays()
        let pointer = pointerLocation()
        let selected = resolveDisplay(request: effective, displays: displays, pointer: pointer) ?? displays.first
        let target = DisplaySelector.resolveForRegion(displays: displays, region: region, fallback: selected)
        let full = try await captureFullCGImage(
            requestPermissionIfNeeded: requestPermissionIfNeeded,
            request: effective,
            pointer: pointer,
            forcedDisplay: target
        )
        guard let cropped = cropCGImage(full.image, displayBounds: full.bounds, region: region) else {
            throw CaptureError.screenshotFailed("区域 \(region) 不在显示器 \(full.displayID) 范围内")
        }
        let encoded = try encodeJPEG(cgImage: cropped, maxLongEdge: maxLongEdge, quality: jpegQuality)
        let cursorDisplayID = DisplaySelector.displayID(containing: full.cursor, in: full.displays)
        return CapturedImage(
            jpegData: encoded.data,
            pixelWidth: encoded.width,
            pixelHeight: encoded.height,
            originalWidth: cropped.width,
            originalHeight: cropped.height,
            displayID: full.displayID,
            displayBounds: region.intersection(full.bounds),
            capturedAt: Date(),
            fingerprint: FrameFingerprint.compute(from: cropped),
            displayUUID: full.display.uuid,
            displayScale: full.display.scale,
            displayPixelWidth: full.display.pixelWidth,
            displayPixelHeight: full.display.pixelHeight,
            cursorLocation: full.cursor,
            cursorDisplayID: cursorDisplayID,
            cursorOnSelectedDisplay: cursorDisplayID == full.displayID
        )
    }

    /// 从已有 JPEG/PNG 数据计算指纹（离线 --image / 门控兼容）。
    public static func fingerprint(ofImageData data: Data) -> FrameFingerprint? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return FrameFingerprint.compute(from: image)
    }

    /// 抓取可执行动作的屏幕范围（所有活动显示器的并集，CG 全局坐标，左上角原点）。
    public static func unionDisplayBounds() -> CGRect {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        var result = CGRect.null
        for id in ids.prefix(Int(count)) {
            result = result.union(CGDisplayBounds(id))
        }
        return result.isNull ? CGRect(x: 0, y: 0, width: 1440, height: 900) : result
    }

    public static func mainScreenDisplayID() -> CGDirectDisplayID {
        if let screen = NSScreen.main,
           let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return number.uint32Value
        }
        return CGMainDisplayID()
    }

    /// 纯离线可测：把 CGImage 缩放到最长边 maxLongEdge 并编码为 JPEG。
    public static func encodeJPEG(
        cgImage: CGImage,
        maxLongEdge: Int,
        quality: Double
    ) throws -> (data: Data, width: Int, height: Int) {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else {
            throw CaptureError.encodeFailed("源图像尺寸为 0")
        }
        let limitedEdge = max(1, maxLongEdge)
        let scale = min(1.0, Double(limitedEdge) / Double(max(srcW, srcH)))
        let dstW = max(1, Int((Double(srcW) * scale).rounded()))
        let dstH = max(1, Int((Double(srcH) * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.encodeFailed("无法创建位图上下文")
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        guard let resized = context.makeImage() else {
            throw CaptureError.encodeFailed("无法生成缩放图像")
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw CaptureError.encodeFailed("无法创建 JPEG 编码器")
        }
        let clampedQuality = max(0.05, min(1.0, quality))
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality
        ]
        CGImageDestinationAddImage(destination, resized, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.encodeFailed("JPEG 编码失败")
        }
        return (output as Data, dstW, dstH)
    }

    /// 读取已有 JPEG/PNG 文件尺寸（用于 --image 离线测试）。
    public static func imageDimensions(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }
}
