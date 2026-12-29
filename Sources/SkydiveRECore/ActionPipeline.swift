import Foundation
import CoreGraphics

// MARK: - 帧令牌与动作上下文（s2 只建接口，帧新鲜度校验在 s3 接入）

public struct CaptureIdentity: Equatable, Sendable {
    public let generation: UInt64
    public let displayID: CGDirectDisplayID

    public init(generation: UInt64, displayID: CGDirectDisplayID) {
        self.generation = generation
        self.displayID = displayID
    }
}

public struct FrameToken: Equatable, Sendable {
    public let sequence: UInt64
    public let displayGeneration: UInt64
    public let displayID: CGDirectDisplayID
    public let capturedAt: Date
    public let processedAt: Date
    public let source: CaptureSource

    public init(
        sequence: UInt64,
        displayGeneration: UInt64 = 0,
        displayID: CGDirectDisplayID = 0,
        capturedAt: Date,
        processedAt: Date,
        source: CaptureSource = .continuousStream
    ) {
        self.sequence = sequence
        self.displayGeneration = displayGeneration
        self.displayID = displayID
        self.capturedAt = capturedAt
        self.processedAt = processedAt
        self.source = source
    }

    public static func == (lhs: FrameToken, rhs: FrameToken) -> Bool {
        lhs.sequence == rhs.sequence
            && lhs.displayGeneration == rhs.displayGeneration
            && lhs.displayID == rhs.displayID
            && lhs.capturedAt == rhs.capturedAt
            && lhs.processedAt == rhs.processedAt
            && lhs.source.rawValue == rhs.source.rawValue
    }
}

public struct ActionExecutionContext: Equatable, Sendable {
    public let commandID: String
    public let round: Int
    public let streamSeq: UInt64
    public let frameToken: FrameToken?

    public init(
        commandID: String,
        round: Int,
        streamSeq: UInt64,
        frameToken: FrameToken? = nil
    ) {
        self.commandID = commandID
        self.round = round
        self.streamSeq = streamSeq
        self.frameToken = frameToken
    }

    public init(queuedAction: QueuedAction) {
        self.commandID = queuedAction.commandID
        self.round = queuedAction.round
        self.streamSeq = queuedAction.streamSeq
        self.frameToken = queuedAction.frameToken
    }
}

public struct QueuedAction: Equatable, Sendable {
    public let commandID: String
    public let round: Int
    public let streamSeq: UInt64
    public let action: Action
    public let rawLine: String
    public let frameToken: FrameToken?
    public let enqueuedAt: Date

    public init(
        round: Int,
        streamSeq: UInt64,
        action: Action,
        rawLine: String,
        frameToken: FrameToken? = nil,
        enqueuedAt: Date = Date(),
        commandID: String? = nil
    ) {
        self.commandID = commandID ?? "r\(round)-c\(streamSeq)"
        self.round = round
        self.streamSeq = streamSeq
        self.action = action
        self.rawLine = rawLine
        self.frameToken = frameToken
        self.enqueuedAt = enqueuedAt
    }
}

// MARK: - 串行动作队列与轮次账本

/// 专用串行动作队列：SSE 消费者只入队，动作在独立串行队列中按 FIFO 执行。
public final class TaskActionQueue: @unchecked Sendable {
    public static let label = "io.github.cleanroom.skydive-re.action-queue"

    public typealias Handler = (QueuedAction, Int, Int) -> Void

    private let queue = DispatchQueue(label: TaskActionQueue.label)
    private let lock = NSLock()
    private var pending: [QueuedAction] = []
    private var roundCounters: [Int: Int] = [:]
    private var handler: Handler?

    public init(handler: Handler? = nil) {
        self.handler = handler
    }

    public func setHandler(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    /// 入队并安排一次串行消费；并发调用时保持锁内调度顺序。
    public func enqueue(_ item: QueuedAction) {
        lock.lock()
        pending.append(item)
        queue.async { [weak self] in
            self?.drainNext()
        }
        lock.unlock()
    }

    /// 丢弃尚未开始执行的排队动作，不打断正在执行的动作；返回丢弃数量。
    @discardableResult
    public func discardPending() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = pending.count
        pending.removeAll()
        return count
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    public func resetRoundCounter(_ round: Int) {
        lock.lock()
        roundCounters[round] = 0
        lock.unlock()
    }

    public func resetAllCounters() {
        lock.lock()
        roundCounters.removeAll()
        lock.unlock()
    }

    /// 在队列执行完此前所有已排任务后回调；不会阻塞 SSE 消费线程或主线程。
    public func barrier(_ completion: @escaping () -> Void) {
        queue.async(execute: completion)
    }

    /// 异步等待当前已入队动作全部执行完成（以 continuation 回到调用任务，不阻塞主线程）。
    public func waitForBarrier() async {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    /// 同步等待 barrier，仅供离线测试/受控退出路径使用，不要在 UI 主线程调用。
    @discardableResult
    public func waitForBarrierSync(timeout: TimeInterval = 5) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        queue.async { semaphore.signal() }
        return semaphore.wait(timeout: .now() + max(0, timeout)) == .success
    }

    private func drainNext() {
        var item: QueuedAction?
        var index = 0
        var total = 1
        var currentHandler: Handler?
        lock.lock()
        if !pending.isEmpty {
            let next = pending.removeFirst()
            item = next
            let previous = roundCounters[next.round] ?? 0
            index = previous
            roundCounters[next.round] = previous + 1
            let remainingInRound = pending.reduce(0) { $0 + ($1.round == next.round ? 1 : 0) }
            total = previous + 1 + remainingInRound
            currentHandler = handler
        }
        lock.unlock()
        guard let item, let currentHandler else { return }
        currentHandler(item, index, total)
    }
}

public struct RoundExecutionEntry: Equatable, Sendable {
    public let queuedAction: QueuedAction
    public let index: Int
    public let total: Int
    public let record: ExecutionRecord
    public let startedAt: Date
    public let finishedAt: Date

    public init(
        queuedAction: QueuedAction,
        index: Int,
        total: Int,
        record: ExecutionRecord,
        startedAt: Date,
        finishedAt: Date
    ) {
        self.queuedAction = queuedAction
        self.index = index
        self.total = total
        self.record = record
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

/// 轮次动作账本：动作队列消费者写入，轮末 barrier 后由任务循环统一读取并合并。
public final class RoundExecutionLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [RoundExecutionEntry] = []

    public init() {}

    public func append(_ entry: RoundExecutionEntry) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    public func snapshot() -> [RoundExecutionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// 取出并清空当前账本（保持执行顺序）。
    public func drain() -> [RoundExecutionEntry] {
        lock.lock()
        defer { lock.unlock() }
        let result = entries
        entries.removeAll()
        return result
    }

    public func reset() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

// MARK: - 流活动计时挂起

/// 确认等待期间冻结流空闲/总时长计时；动作线程 suspend/resume，看门狗线程只读。
public final class StreamActivitySuspension: @unchecked Sendable {
    private let lock = NSLock()
    private let nowProvider: () -> Date
    private var suspendedSince: Date?
    private var suspendCount = 0
    private var accumulated: TimeInterval = 0

    public init(nowProvider: @escaping () -> Date = Date.init) {
        self.nowProvider = nowProvider
    }

    /// 原子读取累计挂起秒数；当前仍处于挂起时包含已持续的那一段。
    public var suspendedTotal: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentTotalLocked()
    }

    public var isSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return suspendCount > 0
    }

    public func suspend() {
        lock.lock()
        defer { lock.unlock() }
        if suspendCount == 0 {
            suspendedSince = nowProvider()
        }
        suspendCount += 1
    }

    public func resume() {
        lock.lock()
        defer { lock.unlock() }
        guard suspendCount > 0 else { return }
        suspendCount -= 1
        if suspendCount == 0 {
            if let since = suspendedSince {
                accumulated += max(0, nowProvider().timeIntervalSince(since))
            }
            suspendedSince = nil
        }
    }

    public func reset() {
        lock.lock()
        suspendCount = 0
        suspendedSince = nil
        accumulated = 0
        lock.unlock()
    }

    public func activeElapsed(attemptStarted: Date, now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(attemptStarted) - suspendedTotal)
    }

    private func currentTotalLocked() -> TimeInterval {
        var total = accumulated
        if suspendCount > 0, let since = suspendedSince {
            total += max(0, nowProvider().timeIntervalSince(since))
        }
        return total
    }
}

// MARK: - 确认门

public struct ConfirmationRequest: Equatable, Sendable {
    public static let defaultTimeoutSeconds: TimeInterval = 15
    public static let timeoutRange: ClosedRange<TimeInterval> = 1...120
    public static let defaultTimeoutNumberText = "15"

    public let commandID: String
    public let streamSeq: UInt64
    public let action: Action
    public let title: String
    public let reason: String
    public let timeoutSeconds: TimeInterval

    public init(
        commandID: String = "r0-c0",
        streamSeq: UInt64 = 0,
        action: Action,
        title: String = "操作确认",
        reason: String,
        timeoutSeconds: TimeInterval = ConfirmationRequest.defaultTimeoutSeconds
    ) {
        self.commandID = commandID
        self.streamSeq = streamSeq
        self.action = action
        self.title = title
        self.reason = reason
        self.timeoutSeconds = Self.normalizedTimeout(timeoutSeconds)
    }

    public static func normalizedTimeout(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite else { return defaultTimeoutSeconds }
        return max(timeoutRange.lowerBound, min(timeoutRange.upperBound, raw))
    }

    public var timeoutNumberText: String {
        if timeoutSeconds.rounded() == timeoutSeconds {
            return String(Int(timeoutSeconds))
        }
        return String(format: "%.1f", timeoutSeconds)
    }
}

/// 异步交互确认代理：
/// - 同一时刻至多 1 个确认面板（currentPending），其余按 FIFO 排队；
/// - 确认等待期间通过 StreamActivitySuspension 冻结流计时；
/// - cancelQueued(upTo:) 设置取消屏障，立即取消当前与 streamSeq <= 屏障的排队确认，不弹窗、不点击；
/// - 超时返回 .cancel("确认超时（Ns）")；无确认通道安全失败。
public final class ConfirmationBroker: ConfirmationProviding, @unchecked Sendable {
    public typealias Presenter = (ConfirmationRequest, @escaping (ConfirmationResult) -> Void) -> Void
    public typealias Dismisser = () -> Void

    private final class Pending: @unchecked Sendable {
        let id: UInt64
        let request: ConfirmationRequest
        let semaphore = DispatchSemaphore(value: 0)
        var result: ConfirmationResult?
        var suspension: StreamActivitySuspension?
        var timeoutWorkItem: DispatchWorkItem?

        init(id: UInt64, request: ConfirmationRequest) {
            self.id = id
            self.request = request
        }
    }

    private let lock = NSLock()
    private var nextID: UInt64 = 1
    private var current: Pending?
    private var waiting: [Pending] = []
    private var cancelBarrierActive = false
    private var cancelBarrierSeq: UInt64 = 0
    private var cancelBarrierReason: String?
    private var presenter: Presenter?
    private var dismisser: Dismisser?
    private var suspension: StreamActivitySuspension?

    public init(
        suspension: StreamActivitySuspension? = nil,
        presenter: Presenter? = nil,
        dismisser: Dismisser? = nil
    ) {
        self.suspension = suspension
        self.presenter = presenter
        self.dismisser = dismisser
    }

    public func setPresenter(_ presenter: Presenter?, dismisser: Dismisser? = nil) {
        lock.lock()
        self.presenter = presenter
        if let dismisser { self.dismisser = dismisser }
        lock.unlock()
    }

    public func setSuspension(_ suspension: StreamActivitySuspension?) {
        lock.lock()
        self.suspension = suspension
        lock.unlock()
    }

    /// 新一轮开始时解除上一轮的取消屏障。
    public func beginRound() {
        lock.lock()
        cancelBarrierActive = false
        cancelBarrierSeq = 0
        cancelBarrierReason = nil
        lock.unlock()
    }

    public func resetCancelBarrier() {
        beginRound()
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return (current == nil ? 0 : 1) + waiting.count
    }

    public var pausedConfirmation: ConfirmationRequest? {
        lock.lock()
        defer { lock.unlock() }
        return current?.request
    }

    public func confirm(action: Action, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        confirm(request: ConfirmationRequest(
            action: action,
            title: "Guardian 安全复核",
            reason: reason,
            timeoutSeconds: timeoutSeconds
        ))
    }

    public func confirm(action: Action, title: String, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        confirm(request: ConfirmationRequest(
            action: action,
            title: title,
            reason: reason,
            timeoutSeconds: timeoutSeconds
        ))
    }

    public func confirm(request: ConfirmationRequest) -> ConfirmationResult {
        let pending: Pending
        var startNow = false
        var immediateCancel: ConfirmationResult?
        lock.lock()
        if cancelBarrierActive && request.streamSeq <= cancelBarrierSeq {
            immediateCancel = .cancel(cancelBarrierReason ?? "模型请求 cancelConfirmation")
            pending = Pending(id: 0, request: request)
        } else {
            let id = nextID
            nextID &+= 1
            pending = Pending(id: id, request: request)
            if current == nil {
                current = pending
                startNow = true
            } else {
                waiting.append(pending)
            }
        }
        lock.unlock()
        if let immediateCancel { return immediateCancel }

        if startNow {
            start(pending)
        }
        let waitLimit = pending.request.timeoutSeconds + 5
        if pending.semaphore.wait(timeout: .now() + waitLimit) == .timedOut {
            let timeoutResult = ConfirmationResult.cancel("确认超时（\(pending.request.timeoutNumberText)s）")
            resolve(pending, result: timeoutResult)
            return timeoutResult
        }
        lock.lock()
        let result = pending.result ?? .cancel("未确认")
        lock.unlock()
        return result
    }

    @discardableResult
    public func cancelPendingConfirmation(reason: String) -> Bool {
        cancelCurrent(reason: reason)
    }

    /// 取消当前确认与所有 streamSeq <= upTo 的排队确认；返回取消数量。
    @discardableResult
    public func cancelQueued(upTo streamSeq: UInt64, reason: String) -> Int {
        var toResolve: [Pending] = []
        var cancelledCurrent = false
        var nextToStart: Pending?
        lock.lock()
        if !cancelBarrierActive || streamSeq > cancelBarrierSeq {
            cancelBarrierActive = true
            cancelBarrierSeq = streamSeq
            cancelBarrierReason = reason
        }
        let barrier = cancelBarrierSeq
        if let cur = current, cur.request.streamSeq <= barrier {
            toResolve.append(cur)
            current = nil
            cancelledCurrent = true
        }
        let keptWaiting = waiting.filter { $0.request.streamSeq > barrier }
        let removedWaiting = waiting.filter { $0.request.streamSeq <= barrier }
        waiting = keptWaiting
        toResolve.append(contentsOf: removedWaiting)
        if cancelledCurrent {
            var kept = keptWaiting
            if !kept.isEmpty {
                nextToStart = kept.removeFirst()
                waiting = kept
                current = nextToStart
            }
        }
        lock.unlock()

        for pending in toResolve {
            finishResolved(pending, result: .cancel(reason))
        }
        if let nextToStart {
            start(nextToStart)
        }
        return toResolve.count
    }

    @discardableResult
    public func cancelAll(reason: String) -> Int {
        var toResolve: [Pending] = []
        lock.lock()
        cancelBarrierActive = true
        cancelBarrierSeq = UInt64.max
        cancelBarrierReason = reason
        if let cur = current {
            toResolve.append(cur)
            current = nil
        }
        toResolve.append(contentsOf: waiting)
        waiting.removeAll()
        lock.unlock()
        for pending in toResolve {
            finishResolved(pending, result: .cancel(reason))
        }
        return toResolve.count
    }

    @discardableResult
    public func cancelCurrent(reason: String) -> Bool {
        var cur: Pending?
        var nextToStart: Pending?
        lock.lock()
        if let active = current {
            cur = active
            current = nil
            if !waiting.isEmpty {
                nextToStart = waiting.removeFirst()
                current = nextToStart
            }
        }
        lock.unlock()
        guard let cur else { return false }
        finishResolved(cur, result: .cancel(reason))
        if let nextToStart {
            start(nextToStart)
        }
        return true
    }

    private func start(_ pending: Pending) {
        lock.lock()
        let presenter = self.presenter
        let suspension = self.suspension
        lock.unlock()

        guard let presenter else {
            resolve(
                pending,
                result: .cancel("confirm 需要交互确认，但没有可用确认通道（安全失败，未点击）")
            )
            return
        }

        pending.suspension = suspension
        suspension?.suspend()

        let work = DispatchWorkItem { [weak self] in
            self?.resolve(
                pending,
                result: .cancel("确认超时（\(pending.request.timeoutNumberText)s）")
            )
        }
        pending.timeoutWorkItem = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + pending.request.timeoutSeconds,
            execute: work
        )

        DispatchQueue.main.async {
            presenter(pending.request) { [weak self] result in
                self?.resolve(pending, result: result)
            }
        }
    }

    private func resolve(_ pending: Pending, result: ConfirmationResult) {
        var wasCurrent = false
        var nextToStart: Pending?
        lock.lock()
        guard pending.result == nil else {
            lock.unlock()
            return
        }
        pending.result = result
        pending.timeoutWorkItem?.cancel()
        pending.timeoutWorkItem = nil
        if current === pending {
            current = nil
            wasCurrent = true
            if !waiting.isEmpty {
                nextToStart = waiting.removeFirst()
                current = nextToStart
            }
        } else if let idx = waiting.firstIndex(where: { $0 === pending }) {
            waiting.remove(at: idx)
        }
        let suspension = pending.suspension
        let dismisser = self.dismisser
        lock.unlock()

        pending.semaphore.signal()
        if wasCurrent {
            suspension?.resume()
            if !Thread.isMainThread {
                DispatchQueue.main.async {
                    dismisser?()
                }
            } else {
                dismisser?()
            }
        }
        if let nextToStart {
            start(nextToStart)
        }
    }

    private func finishResolved(
        _ pending: Pending,
        result: ConfirmationResult,
        resumeSuspension: Bool = true,
        dismiss: Bool = true
    ) {
        lock.lock()
        if pending.result != nil {
            lock.unlock()
            return
        }
        pending.result = result
        pending.timeoutWorkItem?.cancel()
        pending.timeoutWorkItem = nil
        if let idx = waiting.firstIndex(where: { $0 === pending }) {
            waiting.remove(at: idx)
        }
        let suspension = pending.suspension
        let dismisser = self.dismisser
        lock.unlock()

        pending.semaphore.signal()
        if resumeSuspension {
            suspension?.resume()
        }
        if dismiss {
            if Thread.isMainThread {
                dismisser?()
            } else {
                DispatchQueue.main.async {
                    dismisser?()
                }
            }
        }
    }
}

// MARK: - 轮次打断控制

public enum RoundInterruptionReason: Equatable, Sendable {
    case physicalInput(at: Date, monotonic: Double)
    case userStop
    case cancelled
}

public struct RoundInterruption: Equatable, Sendable {
    public let reason: RoundInterruptionReason
    public let occurredAt: Date

    public init(reason: RoundInterruptionReason, occurredAt: Date = Date()) {
        self.reason = reason
        self.occurredAt = occurredAt
    }

    public static func physicalInput(at date: Date, monotonic: Double) -> RoundInterruption {
        RoundInterruption(reason: .physicalInput(at: date, monotonic: monotonic), occurredAt: date)
    }

    public var isPhysicalInput: Bool {
        if case .physicalInput = reason { return true }
        return false
    }

    public var physicalInputWallTime: Date? {
        if case .physicalInput(let at, _) = reason { return at }
        return nil
    }

    public var physicalInputMonotonic: Double? {
        if case .physicalInput(_, let monotonic) = reason { return monotonic }
        return nil
    }
}

/// 任务级轮次打断控制：首次打断锁存，避免同一轮重复触发。
public final class TaskRunControl: @unchecked Sendable {
    private let lock = NSLock()
    private var interruption: RoundInterruption?

    public init() {}

    /// 返回 true 表示本次新设置打断；同一轮后续重复调用不会覆盖首次原因。
    @discardableResult
    public func interruptRound(_ interruption: RoundInterruption) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard self.interruption == nil else { return false }
        self.interruption = interruption
        return true
    }

    @discardableResult
    public func interruptRound(_ reason: RoundInterruptionReason) -> Bool {
        let date: Date
        if case .physicalInput(let at, _) = reason { date = at } else { date = Date() }
        return interruptRound(RoundInterruption(reason: reason, occurredAt: date))
    }

    public var isInterrupted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return interruption != nil
    }

    public var currentInterruption: RoundInterruption? {
        lock.lock()
        defer { lock.unlock() }
        return interruption
    }

    public func clearInterruption() {
        lock.lock()
        interruption = nil
        lock.unlock()
    }
}

// MARK: - 按住的键鼠登记与释放

public struct HeldKeyRecord: Equatable, Sendable {
    public let keyCode: CGKeyCode
    public let flags: CGEventFlags
    public let target: EventDeliveryTarget
    public let name: String

    public init(keyCode: CGKeyCode, flags: CGEventFlags = [], target: EventDeliveryTarget = .global, name: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.target = target
        self.name = name
    }
}

public struct ReleaseReport: Equatable, Sendable {
    public let heldKeys: Int
    public let heldMouseButtons: Int
    public let transientKeys: Int
    public let transientMouseButtons: Int

    public init(
        heldKeys: Int = 0,
        heldMouseButtons: Int = 0,
        transientKeys: Int = 0,
        transientMouseButtons: Int = 0
    ) {
        self.heldKeys = heldKeys
        self.heldMouseButtons = heldMouseButtons
        self.transientKeys = transientKeys
        self.transientMouseButtons = transientMouseButtons
    }

    public var total: Int {
        heldKeys + heldMouseButtons + transientKeys + transientMouseButtons
    }

    public var isEmpty: Bool { total == 0 }
}

public struct HeldInputSnapshot: Equatable, Sendable {
    public let keys: [String]
    public let mouseButtons: [String]
    public let transientKeys: [String]
    public let transientMouseButtons: [String]

    public init(
        keys: [String] = [],
        mouseButtons: [String] = [],
        transientKeys: [String] = [],
        transientMouseButtons: [String] = []
    ) {
        self.keys = keys
        self.mouseButtons = mouseButtons
        self.transientKeys = transientKeys
        self.transientMouseButtons = transientMouseButtons
    }

    public var transientDownCount: Int {
        transientKeys.count + transientMouseButtons.count
    }

    public var isEmpty: Bool {
        keys.isEmpty && mouseButtons.isEmpty && transientKeys.isEmpty && transientMouseButtons.isEmpty
    }
}

/// 线程安全登记表：同时记录 `hold` 保持态与点击/打字/拖拽期间的瞬态 down。
public final class HeldInputRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var heldKeys: [HeldKeyRecord] = []
    private var heldMouseButtons: [String] = []
    private var transientKeys: [HeldKeyRecord] = []
    private var transientMouseButtons: [String] = []

    public init() {}

    public func registerHeldKey(_ record: HeldKeyRecord) {
        lock.lock()
        if let index = heldKeys.firstIndex(where: { $0.keyCode == record.keyCode }) {
            heldKeys[index] = record
        } else {
            heldKeys.append(record)
        }
        lock.unlock()
    }

    public func removeHeldKey(keyCode: CGKeyCode) -> HeldKeyRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = heldKeys.firstIndex(where: { $0.keyCode == keyCode }) else { return nil }
        return heldKeys.remove(at: index)
    }

    public func heldKey(keyCode: CGKeyCode) -> HeldKeyRecord? {
        lock.lock()
        defer { lock.unlock() }
        return heldKeys.first(where: { $0.keyCode == keyCode })
    }

    public func takeAllHeldKeys() -> [HeldKeyRecord] {
        lock.lock()
        defer { lock.unlock() }
        let result = heldKeys
        heldKeys.removeAll()
        return result
    }

    public func registerTransientKey(_ record: HeldKeyRecord) {
        lock.lock()
        if let index = transientKeys.firstIndex(where: { $0.keyCode == record.keyCode && $0.target == record.target }) {
            transientKeys[index] = record
        } else {
            transientKeys.append(record)
        }
        lock.unlock()
    }

    public func unregisterTransientKey(keyCode: CGKeyCode, target: EventDeliveryTarget? = nil) {
        lock.lock()
        if let target {
            transientKeys.removeAll { $0.keyCode == keyCode && $0.target == target }
        } else {
            transientKeys.removeAll { $0.keyCode == keyCode }
        }
        lock.unlock()
    }

    public func registerHeldMouse(_ button: String) {
        lock.lock()
        if !heldMouseButtons.contains(button) { heldMouseButtons.append(button) }
        lock.unlock()
    }

    public func removeHeldMouse(_ button: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = heldMouseButtons.count
        heldMouseButtons.removeAll { $0 == button }
        return heldMouseButtons.count != before
    }

    public func takeAllHeldMouseButtons() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let result = heldMouseButtons
        heldMouseButtons.removeAll()
        return result
    }

    public func registerTransientMouse(_ button: String) {
        lock.lock()
        if !transientMouseButtons.contains(button) { transientMouseButtons.append(button) }
        lock.unlock()
    }

    public func unregisterTransientMouse(_ button: String) {
        lock.lock()
        transientMouseButtons.removeAll { $0 == button }
        lock.unlock()
    }

    public func promoteTransientMouseToHeld(_ button: String) {
        lock.lock()
        transientMouseButtons.removeAll { $0 == button }
        if !heldMouseButtons.contains(button) { heldMouseButtons.append(button) }
        lock.unlock()
    }

    public func snapshot() -> HeldInputSnapshot {
        lock.lock()
        defer { lock.unlock() }
        func displayName(_ record: HeldKeyRecord) -> String {
            HeldModifierSnapshot.normalizeModifierName(record.name) ?? record.name
        }
        return HeldInputSnapshot(
            keys: heldKeys.map(displayName),
            mouseButtons: heldMouseButtons,
            transientKeys: transientKeys.map(displayName),
            transientMouseButtons: transientMouseButtons
        )
    }

    public var isEmpty: Bool {
        snapshot().isEmpty
    }

    public struct ReleaseBatch: Sendable {
        public let heldKeys: [HeldKeyRecord]
        public let heldMouseButtons: [String]
        public let transientKeys: [HeldKeyRecord]
        public let transientMouseButtons: [String]
    }

    /// 原子取出并清空全部登记，供 releaseAllHeldInputs 幂等补发 up。
    public func takeAllForRelease() -> ReleaseBatch {
        lock.lock()
        defer { lock.unlock() }
        let batch = ReleaseBatch(
            heldKeys: heldKeys,
            heldMouseButtons: heldMouseButtons,
            transientKeys: transientKeys,
            transientMouseButtons: transientMouseButtons
        )
        heldKeys.removeAll()
        heldMouseButtons.removeAll()
        transientKeys.removeAll()
        transientMouseButtons.removeAll()
        return batch
    }

    public func clearAll() {
        _ = takeAllForRelease()
    }
}

extension ExecutionRecord: Equatable {
    public static func == (lhs: ExecutionRecord, rhs: ExecutionRecord) -> Bool {
        lhs.action == rhs.action && lhs.outcome == rhs.outcome
    }
}

// MARK: - 任务级执行作用域与同步辅助

/// 任务级执行作用域：跨轮保留执行器、复核器、确认门、动作队列、打断控制与账本；每轮仅更新执行器 mapper。
public final class TaskExecutionScope: @unchecked Sendable {
    public let safetyGate: SafetyGate
    public let safetyReviewer: ActionSafetyReviewer
    public let confirmationBroker: ConfirmationBroker
    public let streamSuspension: StreamActivitySuspension
    public let actionQueue: TaskActionQueue
    public let runControl: TaskRunControl
    public let ledger: RoundExecutionLedger
    public let executor: InputExecutor

    public init(
        safetyGate: SafetyGate,
        safetyReviewer: ActionSafetyReviewer,
        confirmationBroker: ConfirmationBroker,
        streamSuspension: StreamActivitySuspension,
        actionQueue: TaskActionQueue,
        runControl: TaskRunControl,
        ledger: RoundExecutionLedger,
        executor: InputExecutor
    ) {
        self.safetyGate = safetyGate
        self.safetyReviewer = safetyReviewer
        self.confirmationBroker = confirmationBroker
        self.streamSuspension = streamSuspension
        self.actionQueue = actionQueue
        self.runControl = runControl
        self.ledger = ledger
        self.executor = executor
    }

    @discardableResult
    public func releaseAllHeldInputs() -> ReleaseReport {
        executor.releaseAllHeldInputs()
    }

    /// 任务结束/取消：取消待确认、释放键鼠并重置任务级安全状态。
    public func finishTask() {
        _ = confirmationBroker.cancelAll(reason: "任务结束")
        _ = actionQueue.discardPending()
        _ = executor.releaseAllHeldInputs()
        executor.resetTaskState()
        runControl.clearInterruption()
        streamSuspension.reset()
        ledger.reset()
        actionQueue.resetAllCounters()
    }
}

/// 锁保护的简易值盒（用于跨线程共享当前轮状态引用等）。
public final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    public init(_ value: T) {
        self.value = value
    }

    public func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// 线程安全的官方安全协调器包装：执行器安全生命周期回调（动作线程）与流消费线程可能并发写入。
public final class SynchronizedSafetyCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var coordinator = OfficialSafetyCoordinator()

    public init() {}

    public func begin(checkID: String) -> OfficialAppEvent {
        lock.lock()
        defer { lock.unlock() }
        return coordinator.begin(checkID: checkID)
    }

    public func finish(checkID: String, outcome: OfficialSafetyOutcome, explanation: String? = nil) -> OfficialAppEvent {
        lock.lock()
        defer { lock.unlock() }
        return coordinator.finish(checkID: checkID, outcome: outcome, explanation: explanation)
    }

    public func requestConfirmation(commandID: String) {
        lock.lock()
        coordinator.requestConfirmation(commandID: commandID)
        lock.unlock()
    }

    public func cancelConfirmation() -> OfficialAppEvent? {
        lock.lock()
        defer { lock.unlock() }
        return coordinator.cancelConfirmation()
    }

    public func resolveConfirmation(commandID: String, outcome: OfficialSafetyOutcome, explanation: String? = nil) -> OfficialAppEvent {
        lock.lock()
        defer { lock.unlock() }
        return coordinator.resolveConfirmation(commandID: commandID, outcome: outcome, explanation: explanation)
    }

    public func recordConfirmed(_ summary: String) {
        lock.lock()
        coordinator.recordConfirmed(summary)
        lock.unlock()
    }

    public var recentConfirmedCommands: [String] {
        lock.lock()
        defer { lock.unlock() }
        return coordinator.recentConfirmedCommands
    }
}
