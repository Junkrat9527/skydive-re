import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

/// 物理输入去抖策略（纯逻辑，可离线自测）：同一时间窗口内的连发事件只触发一次接管。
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

/// 物理输入是否应当接管当前轮（打断本轮、释放、等待新帧；纯逻辑，覆盖全部守卫）。
public enum PhysicalInputTakeoverPolicy {
    public static func shouldTakeOver(
        running: Bool,
        pauseOnPhysicalInput: Bool,
        voiceActive: Bool,
        alreadyPausedOrInterrupted: Bool,
        graceUntil: Date?,
        now: Date
    ) -> Bool {
        guard running, pauseOnPhysicalInput, !voiceActive, !alreadyPausedOrInterrupted else { return false }
        // 点「继续/恢复/启动」本身也是物理点击：事件回调可能晚于 resumeTask/startTask 到达，宽限期内忽略。
        if let graceUntil, graceUntil > now { return false }
        return true
    }
}

public struct PhysicalInputDetection: Equatable, Sendable {
    public let kind: String
    public let timestamp: Date
    public let isSynthetic: Bool

    public init(kind: String, timestamp: Date, isSynthetic: Bool) {
        self.kind = kind
        self.timestamp = timestamp
        self.isSynthetic = isSynthetic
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
            ? "Input Monitoring 已授权：物理键鼠输入默认接管并打断当前轮（释放按键、等新帧）；可在 settings.json 关闭 pauseOnPhysicalInput。"
            : "未授权 Input Monitoring：物理键鼠接管不可用（可手动暂停/停止）；授权系统监听权限后生效。"
    }
}


/// 本 App 注入事件的来源分类（纯逻辑，可离线自测）。
/// 真实物理键鼠事件应当满足：`sourcePID == 0`、`stateID == .hidSystemState` 且未带本 App 标记。
public enum InputEventOrigin: Equatable, Sendable {
    case physical
    case syntheticSelfTagged
    case syntheticSelfPID
    case syntheticOtherProcess
    case syntheticPrivateState
    case syntheticNonHIDState
}

/// 本 App 合成事件的识别标记。
/// CGEventPost 注入到 HID 事件流后，事件源的 `eventSourceUnixProcessID` 可能被系统改写成 0，
/// 仅靠 PID / privateState 判断会把自己的点击、打字误判成物理输入并误触发接管。
/// 因此所有注入事件统一打上 `eventSourceUserData` 魔数，并优先使用 `.privateState` 事件源。
public enum SyntheticEventMarker {
    /// 'SKDR'，32 位内，写入 CGEvent 的 eventSourceUserData。
    public static let magic: Int64 = 0x534B4452

    public static func tag(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: magic)
    }

    public static func isTagged(_ userData: Int64) -> Bool {
        userData == magic
    }

    public static func classify(event: CGEvent, ownPID: Int64) -> InputEventOrigin {
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        let rawState = Int32(event.getIntegerValueField(.eventSourceStateID))
        let stateID = CGEventSourceStateID(rawValue: rawState)
        let userData = event.getIntegerValueField(.eventSourceUserData)
        return PhysicalInputTracker.classify(
            sourcePID: sourcePID,
            ownPID: ownPID,
            stateID: stateID,
            userData: userData
        )
    }

    /// 供 CGEventTap / NSEvent 监听过滤：只有未被标记的真实 HID 事件才算用户物理输入。
    public static func isPhysicalEvent(_ event: CGEvent, ownPID: Int64) -> Bool {
        classify(event: event, ownPID: ownPID) == .physical
    }

    public static func isPhysicalNSEvent(_ event: NSEvent?, ownPID: Int64) -> Bool {
        guard let event else { return false }
        guard let cg = event.cgEvent else { return true }
        return isPhysicalEvent(cg, ownPID: ownPID)
    }
}

/// 本 App 正在注入键鼠事件的活动标记。
/// 用于让 Ctrl+Shift 热键轮询、Esc 轮询等无法读取单条事件字段的后端在注入窗口内跳过采样，
/// 避免合成按键的修饰位/按键状态被误当成用户输入。
public final class SyntheticInputActivity: @unchecked Sendable {
    public static let shared = SyntheticInputActivity()
    private let lock = NSLock()
    private var activeCount = 0
    private var lastActivityAt: TimeInterval = 0
    /// 注入结束后的抑制窗口：覆盖事件排队与轮询间隔。
    public var suppressionWindow: TimeInterval = 0.25

    public init() {}

    public func begin() {
        lock.lock()
        activeCount += 1
        lastActivityAt = Date().timeIntervalSince1970
        lock.unlock()
    }

    public func end() {
        lock.lock()
        activeCount = max(0, activeCount - 1)
        lastActivityAt = Date().timeIntervalSince1970
        lock.unlock()
    }

    public func isActiveOrRecent(at now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if activeCount > 0 { return true }
        return now - lastActivityAt < suppressionWindow
    }

    public func reset() {
        lock.lock()
        activeCount = 0
        lastActivityAt = 0
        lock.unlock()
    }
}

/// 记录最后一次“真实物理输入”的时间；程序通过 CGEventPost/PostToPid 注入的合成事件
/// （eventSourceUnixProcessID != 0，或 private state / 非 HID 状态，或带本 App 标记）不计入，
/// 避免执行器等待自己、也避免把自己的输入误判为物理打断。
public struct PhysicalInputTracker: Equatable, Sendable {
    public private(set) var lastPhysicalInputAt: TimeInterval?

    public init(lastPhysicalInputAt: TimeInterval? = nil) {
        self.lastPhysicalInputAt = lastPhysicalInputAt
    }

    public static func classify(
        sourcePID: Int64,
        ownPID: Int64,
        stateID: CGEventSourceStateID?,
        userData: Int64 = 0
    ) -> InputEventOrigin {
        if SyntheticEventMarker.isTagged(userData) { return .syntheticSelfTagged }
        if sourcePID == ownPID { return .syntheticSelfPID }
        // 硬件事件没有来源进程；任何带非 0 来源 PID 的事件都是进程合成的（本进程或其它进程）。
        if sourcePID != 0 { return .syntheticOtherProcess }
        if stateID == .privateState { return .syntheticPrivateState }
        // 只接受真实 HID 事件源；combined/private/未知状态都不是硬件来源。
        if stateID != .hidSystemState { return .syntheticNonHIDState }
        return .physical
    }

    public static func isPhysicalSource(
        sourcePID: Int64,
        ownPID: Int64,
        stateID: CGEventSourceStateID?,
        userData: Int64 = 0
    ) -> Bool {
        classify(sourcePID: sourcePID, ownPID: ownPID, stateID: stateID, userData: userData) == .physical
    }

    @discardableResult
    public mutating func recordIfPhysical(
        sourcePID: Int64,
        ownPID: Int64,
        stateID: CGEventSourceStateID?,
        userData: Int64 = 0,
        at now: TimeInterval
    ) -> Bool {
        guard PhysicalInputTracker.isPhysicalSource(
            sourcePID: sourcePID,
            ownPID: ownPID,
            stateID: stateID,
            userData: userData
        ) else {
            return false
        }
        lastPhysicalInputAt = now
        return true
    }

    public mutating func reset() {
        lastPhysicalInputAt = nil
    }

    public mutating func recordSynthetic(at now: TimeInterval) {
        lastPhysicalInputAt = now
    }
}

/// 全局物理输入监听（CGEventTap listenOnly）。需要 Input Monitoring 权限；
/// 仅监听、不拦截、不修改事件；忽略本进程通过 CGEventPost 注入的合成事件。
public final class PhysicalInputMonitor: @unchecked Sendable {
    public var onPhysicalInput: ((String) -> Void)?
    public var onPhysicalInputEvent: ((PhysicalInputDetection) -> Void)?
    public var onStateChange: ((String) -> Void)?

    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.physical-input")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var policy = PhysicalInputPausePolicy()
    private var tracker = PhysicalInputTracker()
    private let ownPID: Int64
    private let authorizationProvider: () -> Bool

    public init(
        authorizationProvider: @escaping () -> Bool = { PhysicalInputPermission.isListeningAuthorized },
        ownPID: Int64 = Int64(getpid())
    ) {
        self.authorizationProvider = authorizationProvider
        self.ownPID = ownPID
    }

    public var isRunning: Bool {
        queue.sync { tap != nil }
    }

    /// 最后一次真实物理输入的时间（Unix epoch 秒）；未监听到或监听刚启动时返回 nil。
    public func lastPhysicalInputTimestamp() -> TimeInterval? {
        queue.sync { tracker.lastPhysicalInputAt }
    }

    /// 仅测试注入：绕过权限与事件来源分类，记录合成检测并主线程投递回调。
    /// 正常启动的 App 只在 SKYDIVE_E2E_SCENARIO 存在时由驱动调用。
    @discardableResult
    public func injectForE2E(_ kind: String = "键盘", at date: Date = Date()) -> Bool {
        let detection = PhysicalInputDetection(kind: kind, timestamp: date, isSynthetic: true)
        queue.sync {
            tracker.recordSynthetic(at: date.timeIntervalSince1970)
            _ = policy.shouldPause(at: date)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onPhysicalInputEvent?(detection)
            self?.onPhysicalInput?(kind)
        }
        return true
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        // 只用无弹窗预检；未授权时给出应用内说明，不调用 CGRequestListenEventAccess / 不触发 TCC。
        guard authorizationProvider() else {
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
        // 区分真实物理输入与合成事件：本进程注入、其它进程注入、非 HID 状态、带本 App 标记都不算物理输入。
        let origin = SyntheticEventMarker.classify(event: event, ownPID: ownPID)
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let rawState = Int32(event.getIntegerValueField(.eventSourceStateID))
        let stateID = CGEventSourceStateID(rawValue: rawState)
        let userData = event.getIntegerValueField(.eventSourceUserData)
        ingest(
            type: type,
            sourcePID: pid,
            stateID: stateID,
            userData: userData,
            origin: origin,
            at: Date(),
            deliverCallback: true
        )
    }

    /// 自测用：走与 `handle` 相同的分类、记录与暂停判定，但直接给出字段并返回是否触发了暂停。
    @discardableResult
    public func ingestForTesting(
        type: CGEventType,
        sourcePID: Int64,
        stateID: CGEventSourceStateID?,
        userData: Int64 = 0,
        at date: Date = Date()
    ) -> (origin: InputEventOrigin, triggeredPause: Bool) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            return (.physical, false)
        }
        let origin = PhysicalInputTracker.classify(
            sourcePID: sourcePID,
            ownPID: ownPID,
            stateID: stateID,
            userData: userData
        )
        let triggered = ingest(
            type: type,
            sourcePID: sourcePID,
            stateID: stateID,
            userData: userData,
            origin: origin,
            at: date,
            deliverCallback: false
        )
        return (origin, triggered)
    }

    @discardableResult
    private func ingest(
        type: CGEventType,
        sourcePID: Int64,
        stateID: CGEventSourceStateID?,
        userData: Int64,
        origin: InputEventOrigin,
        at date: Date,
        deliverCallback: Bool
    ) -> Bool {
        guard origin == .physical else { return false }
        let now = date.timeIntervalSince1970
        let physical = queue.sync {
            tracker.recordIfPhysical(
                sourcePID: sourcePID,
                ownPID: ownPID,
                stateID: stateID,
                userData: userData,
                at: now
            )
        }
        guard physical else { return false }
        let kind: String
        switch type {
        case .keyDown, .keyUp, .flagsChanged: kind = "键盘"
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = "鼠标点击"
        case .scrollWheel: kind = "滚动"
        default: return false
        }
        let should = queue.sync { policy.shouldPause(at: date) }
        guard should else { return false }
        if deliverCallback {
            let detection = PhysicalInputDetection(kind: kind, timestamp: date, isSynthetic: false)
            DispatchQueue.main.async { [weak self] in
                self?.onPhysicalInputEvent?(detection)
                self?.onPhysicalInput?(kind)
            }
        }
        return true
    }
}
