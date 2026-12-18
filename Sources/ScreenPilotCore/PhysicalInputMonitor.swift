import Foundation
import CoreGraphics
import ApplicationServices

/// 物理输入自动暂停策略（纯逻辑，可离线自测）。
public struct PhysicalInputPausePolicy: Equatable, Sendable {
    public var debounceSeconds: Double
    public private(set) var lastTriggeredAt: Date?

    public init(debounceSeconds: Double = 0.35) {
        self.debounceSeconds = max(0, debounceSeconds)
    }

    /// 判断是否需要触发暂停；同一时间窗口内的连发事件只触发一次。
    public mutating func shouldPause(at now: Date) -> Bool {
        if let last = lastTriggeredAt, now.timeIntervalSince(last) < debounceSeconds {
            return false
        }
        lastTriggeredAt = now
        return true
    }

    public mutating func reset() {
        lastTriggeredAt = nil
    }
}

/// 物理输入是否应当触发自动暂停（纯逻辑，覆盖暂停态/恢复宽限期/语音/开关守卫）。
public enum PhysicalInputPauseDecision {
    public static func shouldPause(
        running: Bool,
        pauseOnPhysicalInput: Bool,
        voiceActive: Bool,
        alreadyPaused: Bool,
        graceUntil: Date?,
        now: Date
    ) -> Bool {
        guard running, pauseOnPhysicalInput, !voiceActive, !alreadyPaused else { return false }
        // 点「继续/恢复/启动」本身也是物理点击：事件回调可能晚于 resumeTask/startTask 到达，宽限期内忽略。
        if let graceUntil, graceUntil > now { return false }
        return true
    }
}

public enum PhysicalInputPermission {
    public static var isListeningAuthorized: Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    public static func requestListeningAccess() -> Bool {
        if CGPreflightListenEventAccess() { return true }
        return CGRequestListenEventAccess()
    }

    public static var guidance: String {
        isListeningAuthorized
            ? "Input Monitoring 已授权，可监听物理键鼠输入并自动暂停任务。"
            : "未授权 Input Monitoring：请在 系统设置 → 隐私与安全性 → 输入监控 勾选 ScreenPilot 后重开，才能启用物理输入自动暂停。"
    }
}


/// 记录最后一次“真实物理输入”的时间；程序通过 CGEventPost/PostToPid 注入的合成事件
/// （eventSourceUnixProcessID != 0，或 private state）不计入，避免执行器等待自己。
public struct PhysicalInputTracker: Equatable, Sendable {
    public private(set) var lastPhysicalInputAt: TimeInterval?

    public init(lastPhysicalInputAt: TimeInterval? = nil) {
        self.lastPhysicalInputAt = lastPhysicalInputAt
    }

    public static func isPhysicalSource(sourcePID: Int64, ownPID: Int64, stateID: CGEventSourceStateID?) -> Bool {
        if sourcePID == ownPID { return false }
        // 硬件事件没有来源进程；任何带非 0 来源 PID 的事件都是进程合成的（本进程或其它进程）。
        if sourcePID != 0 { return false }
        if stateID == .privateState { return false }
        return true
    }

    @discardableResult
    public mutating func recordIfPhysical(
        sourcePID: Int64,
        ownPID: Int64,
        stateID: CGEventSourceStateID?,
        at now: TimeInterval
    ) -> Bool {
        guard PhysicalInputTracker.isPhysicalSource(sourcePID: sourcePID, ownPID: ownPID, stateID: stateID) else {
            return false
        }
        lastPhysicalInputAt = now
        return true
    }

    public mutating func reset() {
        lastPhysicalInputAt = nil
    }
}

/// 全局物理输入监听（CGEventTap listenOnly）。需要 Input Monitoring 权限；
/// 仅监听、不拦截、不修改事件；忽略本进程通过 CGEventPost 注入的合成事件。
public final class PhysicalInputMonitor: @unchecked Sendable {
    public var onPhysicalInput: ((String) -> Void)?
    public var onStateChange: ((String) -> Void)?

    private let queue = DispatchQueue(label: "io.github.cleanroom.screenpilot.physical-input")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var policy = PhysicalInputPausePolicy()
    private var tracker = PhysicalInputTracker()
    private let ownPID = Int64(getpid())

    public init() {}

    public var isRunning: Bool {
        queue.sync { tap != nil }
    }

    /// 最后一次真实物理输入的时间（Unix epoch 秒）；未监听到或监听刚启动时返回 nil。
    public func lastPhysicalInputTimestamp() -> TimeInterval? {
        queue.sync { tracker.lastPhysicalInputAt }
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        guard PhysicalInputPermission.isListeningAuthorized else {
            onStateChange?(PhysicalInputPermission.guidance)
            return false
        }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<PhysicalInputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            monitor.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            onStateChange?("无法创建物理输入监听（Input Monitoring 未授权或被系统拒绝）。")
            return false
        }
        let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        queue.sync {
            self.tap = newTap
            self.source = newSource
            self.policy.reset()
            self.tracker.reset()
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        onStateChange?("物理输入监听已启用（Input Monitoring）。")
        return true
    }

    public func stop() {
        let (oldTap, oldSource): (CFMachPort?, CFRunLoopSource?) = queue.sync {
            let t = tap, s = source
            tap = nil
            source = nil
            policy.reset()
            tracker.reset()
            return (t, s)
        }
        if let oldSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource, .commonModes) }
        if let oldTap {
            CGEvent.tapEnable(tap: oldTap, enable: false)
            CFMachPortInvalidate(oldTap)
        }
    }

    /// 由事件回调调用；也便于测试直接注入类型。
    public func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        // 区分真实物理输入与合成事件：本进程注入、其它进程注入、private state 都不算物理输入。
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let rawState = Int32(event.getIntegerValueField(.eventSourceStateID))
        let stateID = CGEventSourceStateID(rawValue: rawState)
        let now = Date().timeIntervalSince1970
        let physical = queue.sync {
            tracker.recordIfPhysical(sourcePID: pid, ownPID: ownPID, stateID: stateID, at: now)
        }
        guard physical else { return }
        let kind: String
        switch type {
        case .keyDown, .keyUp, .flagsChanged: kind = "键盘"
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = "鼠标点击"
        case .scrollWheel: kind = "滚动"
        default: return
        }
        let should = queue.sync { policy.shouldPause(at: Date()) }
        guard should else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onPhysicalInput?(kind)
        }
    }
}
