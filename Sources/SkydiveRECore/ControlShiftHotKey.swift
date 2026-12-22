import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// Ctrl + Shift 按住说话（PTT）状态机（纯逻辑，可离线自测）。
/// - 组合键同时按下并稳定保持 pressDebounce 后触发 `.pressed`（开始录音）；
/// - 松开 Ctrl 或 Shift 任意一个并稳定 releaseDebounce 后触发 `.released`（结束并提交）；
/// - 按住期间重复事件/按键 repeat 不会重复触发；短于防抖的误触不会触发。
public enum ControlShiftPTTEvent: Equatable, Sendable {
    case pressed
    case released
}

public struct ControlShiftPTTState: Equatable, Sendable {
    public let pressDebounce: TimeInterval
    public let releaseDebounce: TimeInterval
    public private(set) var isComboDown = false
    public private(set) var isRecording = false
    private var pressPendingSince: TimeInterval?
    private var releasePendingSince: TimeInterval?

    public init(pressDebounce: TimeInterval = 0.12, releaseDebounce: TimeInterval = 0.05) {
        self.pressDebounce = max(0, pressDebounce)
        self.releaseDebounce = max(0, releaseDebounce)
    }

    /// 修饰键状态变化时调用；返回本次是否需要触发/结束录音。
    public mutating func update(comboDown: Bool, at now: TimeInterval) -> ControlShiftPTTEvent? {
        if comboDown {
            releasePendingSince = nil
            if !isComboDown {
                isComboDown = true
                pressPendingSince = now
            }
            if !isRecording, let since = pressPendingSince, now - since >= pressDebounce - 1e-9 {
                pressPendingSince = nil
                isRecording = true
                return .pressed
            }
            return nil
        }
        pressPendingSince = nil
        if isComboDown { isComboDown = false }
        guard isRecording else {
            releasePendingSince = nil
            return nil
        }
        if releasePendingSince == nil { releasePendingSince = now }
        if let since = releasePendingSince, now - since >= releaseDebounce - 1e-9 {
            releasePendingSince = nil
            isRecording = false
            return .released
        }
        return nil
    }

    /// 防抖定时器到点时调用；返回是否需要触发/结束录音。
    public mutating func tick(at now: TimeInterval) -> ControlShiftPTTEvent? {
        if isComboDown, !isRecording, let since = pressPendingSince, now - since >= pressDebounce - 1e-9 {
            pressPendingSince = nil
            isRecording = true
            return .pressed
        }
        if !isComboDown, isRecording, let since = releasePendingSince, now - since >= releaseDebounce - 1e-9 {
            releasePendingSince = nil
            isRecording = false
            return .released
        }
        return nil
    }

    /// 距离下一次需要 tick 的秒数；nil 表示当前无需定时器。
    public func nextDeadline(after now: TimeInterval) -> TimeInterval? {
        if isComboDown, !isRecording, let since = pressPendingSince {
            return max(0, pressDebounce - (now - since))
        }
        if !isComboDown, isRecording, let since = releasePendingSince {
            return max(0, releaseDebounce - (now - since))
        }
        return nil
    }

    public mutating func reset() {
        isComboDown = false
        isRecording = false
        pressPendingSince = nil
        releasePendingSince = nil
    }
}

/// 将 CoreGraphics / NSEvent 的修饰键位掩码以及物理键码统一判定为
/// 「Ctrl + Shift 且无 Cmd/Option」；fn 不参与判定也不屏蔽组合。
/// 左右 Ctrl（keyCode 59/62）与左右 Shift（keyCode 56/60）在 flags 中分别
/// 都是 `.maskControl`/`.maskShift`，不影响判断；CapsLock、NumPad 等无关位忽略。
public enum ControlShiftComboMatcher {
    /// kVK_Control（左 Control）
    public static let keyCodeLeftControl: Int64 = 59
    /// kVK_RightControl（右 Control）
    public static let keyCodeRightControl: Int64 = 62
    /// kVK_Shift（左 Shift）
    public static let keyCodeLeftShift: Int64 = 56
    /// kVK_RightShift（右 Shift）
    public static let keyCodeRightShift: Int64 = 60

    public static let controlKeyCodes: Set<Int64> = [keyCodeLeftControl, keyCodeRightControl]
    public static let shiftKeyCodes: Set<Int64> = [keyCodeLeftShift, keyCodeRightShift]
    public static let watchedKeyCodes: Set<Int64> = controlKeyCodes.union(shiftKeyCodes)

    public static let relevantCGFlags: CGEventFlags = [
        .maskControl, .maskShift, .maskCommand, .maskAlternate
    ]
    public static let blockingCGFlags: CGEventFlags = [
        .maskCommand, .maskAlternate
    ]
    public static let relevantNSEventFlags: NSEvent.ModifierFlags = [
        .control, .shift, .command, .option
    ]
    public static let blockingNSEventFlags: NSEvent.ModifierFlags = [
        .command, .option
    ]

    public static func isComboDown(_ flags: CGEventFlags) -> Bool {
        let f = flags.intersection(relevantCGFlags)
        return f.contains(.maskControl)
            && f.contains(.maskShift)
            && !f.contains(.maskCommand)
            && !f.contains(.maskAlternate)
    }

    public static func isComboDown(nseventFlags flags: NSEvent.ModifierFlags) -> Bool {
        let f = flags.intersection(relevantNSEventFlags)
        return f.contains(.control)
            && f.contains(.shift)
            && !f.contains(.command)
            && !f.contains(.option)
    }

    /// 合并键码跟踪结果与 flags 结果后的统一判定。
    public static func isComboDown(controlDown: Bool, shiftDown: Bool, blocked: Bool) -> Bool {
        controlDown && shiftDown && !blocked
    }
}

/// 全局 Ctrl + Shift 按住说话热键（应用内注册，不改系统键盘设置）。
///
/// 输入源（均只读、不拦截、不修改事件）：
/// 1. CGEventTap（`.flagsChanged` + `.keyDown`/`.keyUp`，`.listenOnly`）：
///    - 用 `keyboardEventKeycode` 跟踪物理按键状态：59/62 = 左右 Ctrl、56/60 = 左右 Shift；
///    - 同时保留 flags 位判定（`.maskControl`/`.maskShift`）作为补充；
///    - 按下/松开以 keyCode 跟踪为准，任一键松开即组合结束；Cmd/Option 直接屏蔽；fn 忽略。
/// 2. 20ms 定时器轮询 `CGEventSource.flagsState(.combinedSessionState)` 作为 flags 兜底
///    —— 不依赖事件投递，应用在后台/被其它窗口遮挡时同样有效；flags 兜底不会覆盖
///    keyCode 跟踪出来的按键状态。
/// 3. NSEvent 全局/本地 `flagsChanged` 监听 —— CGEventTap 无法创建时作为最后兜底。
///
/// 防抖/去重/松开任意一个键的时序仍由 `ControlShiftPTTState` 统一处理。
public final class ControlShiftHotKey {
    public static let displayName = "按住 Ctrl + Shift 说话"
    public static let defaultPressDebounce: TimeInterval = 0.12
    public static let defaultReleaseDebounce: TimeInterval = 0.05
    public static let defaultPollInterval: TimeInterval = 0.02

    /// 内部修饰键状态（只在 `queue` 上读写）。
    private struct ModifierState {
        var leftControlDown = false
        var rightControlDown = false
        var leftShiftDown = false
        var rightShiftDown = false
        var cgFlags: CGEventFlags = []
        var nseventFlags: NSEvent.ModifierFlags = []
    }

    private let onPress: () -> Void
    private let onRelease: () -> Void
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.ctrlshift-hotkey")
    private let debugQueue = DispatchQueue(label: "io.github.cleanroom.skydive-re.ctrlshift-hotkey.debug")
    private var state: ControlShiftPTTState
    private var modifiers = ModifierState()
    private var lastComputedComboDown = false
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var pollTimer: DispatchSourceTimer?
    private var tickWork: DispatchWorkItem?
    private let flagsProvider: () -> CGEventFlags
    private let pollInterval: TimeInterval?
    private let hasInjectedFlagsProvider: Bool
    private let ownPID = Int64(getpid())
    private let debugEnabled: Bool
    private let debugLogURL: URL?
    private let systemAccessProvider: () -> Bool
    /// 启动审计/自测用：是否因为输入监控与辅助功能均未授权而跳过全局监听与事件 tap。
    public private(set) var didSkipGlobalBackendsForAuthorization = false

    public init?(
        pressDebounce: TimeInterval = ControlShiftHotKey.defaultPressDebounce,
        releaseDebounce: TimeInterval = ControlShiftHotKey.defaultReleaseDebounce,
        pollInterval: TimeInterval? = ControlShiftHotKey.defaultPollInterval,
        installSystemBackends: Bool = true,
        flagsProvider: (() -> CGEventFlags)? = nil,
        systemAccessProvider: (() -> Bool)? = nil,
        onPress: @escaping () -> Void,
        onRelease: @escaping () -> Void
    ) {
        self.onPress = onPress
        self.onRelease = onRelease
        self.state = ControlShiftPTTState(pressDebounce: pressDebounce, releaseDebounce: releaseDebounce)
        self.flagsProvider = flagsProvider ?? {
            CGEventSource.flagsState(.combinedSessionState)
        }
        // 默认只用无弹窗预检；未授权时不注册全局 monitor / CGEventTap，避免启动或重建热键触发 TCC。
        self.systemAccessProvider = systemAccessProvider ?? {
            SystemInputAuthorization.isAuthorizedForGlobalInput
        }
        self.pollInterval = pollInterval
        self.hasInjectedFlagsProvider = flagsProvider != nil

        let env = ProcessInfo.processInfo.environment
        let debugValue = (env["SKYDIVE_RE_HOTKEY_DEBUG"] ?? "").lowercased()
        self.debugEnabled = ["1", "true", "yes", "on"].contains(debugValue)
        if let customPath = env["SKYDIVE_RE_HOTKEY_DEBUG_FILE"], !customPath.isEmpty {
            self.debugLogURL = URL(fileURLWithPath: customPath)
        } else {
            self.debugLogURL = URL(fileURLWithPath: AppPaths.homeDirectory + "/.local/share/skydive-re/hotkey-debug.log")
        }

        if let pollInterval, pollInterval > 0 {
            startPolling(interval: pollInterval)
        }
        if installSystemBackends {
            registerSystemBackends()
        }
        if pollTimer == nil && globalMonitor == nil && localMonitor == nil && eventTap == nil
            && !hasInjectedFlagsProvider {
            return nil
        }
        if debugEnabled {
            debugLog("init backend=\(self.registrationSummary) file=\(self.debugLogURL?.path ?? "-")")
        }
    }

    deinit {
        unregister()
    }

    public var isRegistered: Bool {
        pollTimer != nil || globalMonitor != nil || localMonitor != nil || eventTap != nil || hasInjectedFlagsProvider
    }

    public var hasGlobalMonitor: Bool {
        globalMonitor != nil || eventTap != nil
    }

    /// 启动审计用：当前实际启用的输入后端摘要。
    public var registrationSummary: String {
        var parts: [String] = []
        if let pollInterval, pollInterval > 0 {
            parts.append(String(format: "轮询 %.0fms(CGEventSource.flagsState maskControl+maskShift)", pollInterval * 1000))
        }
        if eventTap != nil {
            parts.append("CGEventTap(flagsChanged+keyDown/Up, keyCode 59/62+56/60, listenOnly)")
        }
        if globalMonitor != nil {
            parts.append("NSEvent全局")
        }
        if localMonitor != nil {
            parts.append("NSEvent本地")
        }
        if hasInjectedFlagsProvider && pollInterval == nil && eventTap == nil && globalMonitor == nil && localMonitor == nil {
            parts.append("注入flags测试")
        }
        if didSkipGlobalBackendsForAuthorization {
            parts.append("全局后端跳过(输入监控/辅助功能未授权)")
        }
        return parts.isEmpty ? "无可用输入源" : parts.joined(separator: " + ")
    }

    private func startPolling(interval: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // 本 App 注入窗口内跳过 flags 轮询，避免合成 Ctrl/Shift 触发语音热键。
            guard !SyntheticInputActivity.shared.isActiveOrRecent() else { return }
            let flags = self.flagsProvider()
            self.modifiers.cgFlags = flags
            self.applyLocked(comboDown: self.computeComboDownLocked(), source: "poll")
        }
        pollTimer = timer
        timer.resume()
    }

    private func registerSystemBackends() {
        // 本地 monitor 只接收本应用事件，不需要输入监控/辅助功能权限，也不会触发 TCC；
        // 始终保留它 + 20ms flags 轮询作为无权限时的降级后端。
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.process(event)
            return event
        }
        // 全局 monitor 与 listen-only CGEventTap 在未授权时调用可能触发系统 TCC 弹窗；
        // 这里先用无弹窗预检，未授权直接跳过，等待用户从权限引导主动授权或轮询后端继续工作。
        guard systemAccessProvider() else {
            didSkipGlobalBackendsForAuthorization = true
            return
        }
        // NSEvent 全局/本地 flagsChanged：CGEventTap 不可用时的最后兜底。
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.process(event)
        }
        registerEventTap()
    }

    private func registerEventTap() {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let hotKey = Unmanaged<ControlShiftHotKey>.fromOpaque(userInfo).takeUnretainedValue()
            hotKey.handleTapEvent(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else { return }
        let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        eventTap = newTap
        tapSource = newSource
        let addSource = {
            CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
            CGEvent.tapEnable(tap: newTap, enable: true)
        }
        if Thread.isMainThread {
            addSource()
        } else {
            DispatchQueue.main.async(execute: addSource)
        }
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            debugLog("tap re-enabled type=\(type.rawValue)")
            return
        }
        guard type == .flagsChanged || type == .keyDown || type == .keyUp else { return }
        // 忽略本 App / 其它进程 / 非 HID 来源的合成事件（含带 userData 标记的 CGEventPost 注入）。
        guard !shouldIgnoreTapEvent(event) else {
            if debugEnabled {
                let origin = SyntheticEventMarker.classify(event: event, ownPID: ownPID)
                debugLog("tap ignored synthetic origin=\(origin)")
            }
            return
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if type != .flagsChanged && !ControlShiftComboMatcher.watchedKeyCodes.contains(keyCode) {
            // 普通按键不处理；调试模式下记录 keyCode/flags 便于排查异常键码。
            if debugEnabled && !autorepeat {
                debugLog("tap \(Self.typeName(type)) key=\(keyCode) flags=0x\(String(flags.rawValue, radix: 16)) (ignored)")
            }
            return
        }
        let capturedType = type
        queue.async { [weak self] in
            guard let self else { return }
            if self.debugEnabled {
                self.debugLog("tap \(Self.typeName(capturedType)) key=\(keyCode) flags=0x\(String(flags.rawValue, radix: 16)) repeat=\(autorepeat)")
            }
            self.applyKeyEventLocked(type: capturedType, keyCode: keyCode, cgFlags: flags, autorepeat: autorepeat)
        }
    }

    /// 供自测/审计：CGEventTap 是否应忽略该事件（合成来源一律忽略）。
    public func shouldIgnoreTapEvent(_ event: CGEvent) -> Bool {
        !SyntheticEventMarker.isPhysicalEvent(event, ownPID: ownPID)
    }

    /// 供自测/审计：NSEvent 兜底后端是否应忽略该事件（合成来源一律忽略）。
    public func shouldIgnoreNSEvent(_ event: NSEvent?) -> Bool {
        !SyntheticEventMarker.isPhysicalNSEvent(event, ownPID: ownPID)
    }

    private func applyKeyEventLocked(type: CGEventType, keyCode: Int64, cgFlags: CGEventFlags, autorepeat: Bool) {
        applyKeyEventStateLocked(type: type, keyCode: keyCode, cgFlags: cgFlags, autorepeat: autorepeat)
        applyLocked(comboDown: computeComboDownLocked(), source: "tap")
    }

    /// 仅更新修饰键状态（不推进状态机/定时器），供真实事件与自测共用。
    private func applyKeyEventStateLocked(type: CGEventType, keyCode: Int64, cgFlags: CGEventFlags, autorepeat: Bool) {
        modifiers.cgFlags = cgFlags
        switch type {
        case .flagsChanged:
            switch keyCode {
            case ControlShiftComboMatcher.keyCodeLeftControl:
                updateControlFromFlagsChanged(isLeft: true, controlFlagDown: cgFlags.contains(.maskControl))
            case ControlShiftComboMatcher.keyCodeRightControl:
                updateControlFromFlagsChanged(isLeft: false, controlFlagDown: cgFlags.contains(.maskControl))
            case ControlShiftComboMatcher.keyCodeLeftShift:
                updateShiftFromFlagsChanged(isLeft: true, shiftFlagDown: cgFlags.contains(.maskShift))
            case ControlShiftComboMatcher.keyCodeRightShift:
                updateShiftFromFlagsChanged(isLeft: false, shiftFlagDown: cgFlags.contains(.maskShift))
            default:
                break
            }
        case .keyDown:
            guard !autorepeat else { return }
            switch keyCode {
            case ControlShiftComboMatcher.keyCodeLeftControl:
                modifiers.leftControlDown = true
            case ControlShiftComboMatcher.keyCodeRightControl:
                modifiers.rightControlDown = true
            case ControlShiftComboMatcher.keyCodeLeftShift:
                modifiers.leftShiftDown = true
            case ControlShiftComboMatcher.keyCodeRightShift:
                modifiers.rightShiftDown = true
            default:
                break
            }
        case .keyUp:
            switch keyCode {
            case ControlShiftComboMatcher.keyCodeLeftControl:
                modifiers.leftControlDown = false
            case ControlShiftComboMatcher.keyCodeRightControl:
                modifiers.rightControlDown = false
            case ControlShiftComboMatcher.keyCodeLeftShift:
                modifiers.leftShiftDown = false
            case ControlShiftComboMatcher.keyCodeRightShift:
                modifiers.rightShiftDown = false
            default:
                break
            }
        default:
            break
        }
    }

    /// Ctrl 键 flagsChanged：keyCode 区分左右；flags 无 `.maskControl` 时两键都清零。
    private func updateControlFromFlagsChanged(isLeft: Bool, controlFlagDown: Bool) {
        if controlFlagDown {
            if isLeft {
                modifiers.leftControlDown = true
            } else {
                modifiers.rightControlDown = true
            }
        } else {
            modifiers.leftControlDown = false
            modifiers.rightControlDown = false
        }
    }

    /// Shift 键 flagsChanged：keyCode 区分左右；flags 无 `.maskShift` 时两键都清零。
    private func updateShiftFromFlagsChanged(isLeft: Bool, shiftFlagDown: Bool) {
        if shiftFlagDown {
            if isLeft {
                modifiers.leftShiftDown = true
            } else {
                modifiers.rightShiftDown = true
            }
        } else {
            modifiers.leftShiftDown = false
            modifiers.rightShiftDown = false
        }
    }

    private func computeComboDownLocked() -> Bool {
        let cgFlags = modifiers.cgFlags
        // NSEvent 仅在没有 CGEventTap 时作为兜底参与计算，避免两套监控互相覆盖。
        let useNSEvent = eventTap == nil
        let nsFlags = useNSEvent ? modifiers.nseventFlags : []
        let controlActive = modifiers.leftControlDown
            || modifiers.rightControlDown
            || cgFlags.contains(.maskControl)
            || nsFlags.contains(.control)
        let shiftActive = modifiers.leftShiftDown
            || modifiers.rightShiftDown
            || cgFlags.contains(.maskShift)
            || nsFlags.contains(.shift)
        let blocked = !cgFlags.intersection(ControlShiftComboMatcher.blockingCGFlags).isEmpty
            || !nsFlags.intersection(ControlShiftComboMatcher.blockingNSEventFlags).isEmpty
        return ControlShiftComboMatcher.isComboDown(controlDown: controlActive, shiftDown: shiftActive, blocked: blocked)
    }

    public func unregister() {
        pollTimer?.cancel()
        pollTimer = nil
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            if let tapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes)
            }
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
            self.tapSource = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        queue.sync {
            tickWork?.cancel()
            tickWork = nil
            state.reset()
            modifiers = ModifierState()
            lastComputedComboDown = false
        }
    }

    private func process(_ event: NSEvent) {
        guard event.type == .flagsChanged else { return }
        // 过滤本 App 注入的合成 flagsChanged（NSEvent 兜底后端）。
        guard !shouldIgnoreNSEvent(event) else {
            if debugEnabled { debugLog("nsevent ignored synthetic flagsChanged") }
            return
        }
        let keyCode = Int64(event.keyCode)
        let nsFlags = event.modifierFlags
        let hasTap = eventTap != nil
        queue.async { [weak self] in
            guard let self else { return }
            if self.debugEnabled {
                self.debugLog("nsevent flagsChanged key=\(keyCode) flags=0x\(String(nsFlags.rawValue, radix: 16))")
            }
            self.modifiers.nseventFlags = nsFlags
            if !hasTap {
                // 无 CGEventTap 时用 NSEvent 的 keyCode 跟踪按键（否则重复计数）。
                switch keyCode {
                case ControlShiftComboMatcher.keyCodeLeftControl:
                    self.updateControlFromFlagsChanged(isLeft: true, controlFlagDown: nsFlags.contains(.control))
                case ControlShiftComboMatcher.keyCodeRightControl:
                    self.updateControlFromFlagsChanged(isLeft: false, controlFlagDown: nsFlags.contains(.control))
                case ControlShiftComboMatcher.keyCodeLeftShift:
                    self.updateShiftFromFlagsChanged(isLeft: true, shiftFlagDown: nsFlags.contains(.shift))
                case ControlShiftComboMatcher.keyCodeRightShift:
                    self.updateShiftFromFlagsChanged(isLeft: false, shiftFlagDown: nsFlags.contains(.shift))
                default:
                    break
                }
            }
            self.applyLocked(comboDown: self.computeComboDownLocked(), source: "nsevent")
        }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var modifierSummary: String {
        "Lctrl=\(modifiers.leftControlDown) Rctrl=\(modifiers.rightControlDown) Lshift=\(modifiers.leftShiftDown) Rshift=\(modifiers.rightShiftDown) cg=0x\(String(modifiers.cgFlags.rawValue, radix: 16))"
    }

    private func applyLocked(comboDown: Bool, source: String, time: TimeInterval? = nil) {
        let t = time ?? now
        if comboDown != lastComputedComboDown {
            lastComputedComboDown = comboDown
            debugLog("combo \(comboDown ? "DOWN" : "UP") source=\(source) \(self.modifierSummary)")
        }
        if let event = state.update(comboDown: comboDown, at: t) {
            debugLog("PTT \(event == .pressed ? "pressed" : "released") \(self.modifierSummary)")
            dispatch(event)
        }
        scheduleNextTick(at: t)
    }

    private func scheduleNextTick(at time: TimeInterval) {
        tickWork?.cancel()
        tickWork = nil
        guard let delay = state.nextDeadline(after: time) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let t = self.now
            if let event = self.state.tick(at: t) {
                self.debugLog("PTT timer \(event == .pressed ? "pressed" : "released") \(self.modifierSummary)")
                self.dispatch(event)
            }
            self.scheduleNextTick(at: t)
        }
        tickWork = work
        queue.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    private func dispatch(_ event: ControlShiftPTTEvent) {
        switch event {
        case .pressed:
            DispatchQueue.main.async { [weak self] in self?.onPress() }
        case .released:
            DispatchQueue.main.async { [weak self] in self?.onRelease() }
        }
    }

    private func debugLog(_ message: @autoclosure @escaping () -> String) {
        guard debugEnabled, let url = debugLogURL else { return }
        let line = String(format: "%.3f", Date().timeIntervalSince1970) + " " + message()
        debugQueue.async {
            let data = Data((line + "\n").utf8)
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                handle.write(data)
                return
            }
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func typeName(_ type: CGEventType) -> String {
        switch type {
        case .flagsChanged: return "flagsChanged"
        case .keyDown: return "keyDown"
        case .keyUp: return "keyUp"
        default: return "type(\(type.rawValue))"
        }
    }

    /// 供自测直接注入修饰键状态与时间；返回触发的事件。
    @discardableResult
    public func handleFlagsForTesting(comboDown: Bool, at time: TimeInterval) -> ControlShiftPTTEvent? {
        var event: ControlShiftPTTEvent?
        queue.sync {
            event = state.update(comboDown: comboDown, at: time)
        }
        return event
    }

    /// 供自测注入 CGEvent.flags（模拟 CGEventTap flagsChanged 的 flags 判定）；返回触发的事件。
    @discardableResult
    public func handleCGEventFlagsForTesting(_ flags: CGEventFlags, at time: TimeInterval? = nil) -> ControlShiftPTTEvent? {
        var event: ControlShiftPTTEvent?
        queue.sync {
            modifiers.cgFlags = flags
            event = state.update(comboDown: computeComboDownLocked(), at: time ?? now)
        }
        return event
    }

    /// 供自测注入按键事件（keyCode + flags），模拟 CGEventTap 的 flagsChanged/keyDown/keyUp。
    @discardableResult
    public func handleCGEventKeyForTesting(
        eventType: CGEventType = .flagsChanged,
        keyCode: Int64,
        flags: CGEventFlags = [],
        autorepeat: Bool = false,
        at time: TimeInterval? = nil
    ) -> ControlShiftPTTEvent? {
        var event: ControlShiftPTTEvent?
        queue.sync {
            applyKeyEventStateLocked(type: eventType, keyCode: keyCode, cgFlags: flags, autorepeat: autorepeat)
            event = state.update(comboDown: computeComboDownLocked(), at: time ?? now)
        }
        return event
    }

    /// 供自测执行一次轮询采样（读取注入的 flagsProvider）；返回触发的事件。
    @discardableResult
    public func pollFlagsForTesting(at time: TimeInterval? = nil) -> ControlShiftPTTEvent? {
        var event: ControlShiftPTTEvent?
        queue.sync {
            let flags = flagsProvider()
            modifiers.cgFlags = flags
            event = state.update(comboDown: computeComboDownLocked(), at: time ?? now)
        }
        return event
    }

    /// 供自测推进防抖定时器；返回触发的事件。
    @discardableResult
    public func tickForTesting(at time: TimeInterval) -> ControlShiftPTTEvent? {
        var event: ControlShiftPTTEvent?
        queue.sync {
            event = state.tick(at: time)
        }
        return event
    }

    /// 供自测直接查询当前状态。
    public var isRecordingForTesting: Bool {
        queue.sync { state.isRecording }
    }
}
