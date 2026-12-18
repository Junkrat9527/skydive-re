import Foundation

/// 可暂停/恢复的控制器：运行循环在每步/每个动作前调用 `waitIfPaused`。
public final class PauseController: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var stopped = false

    public init() {}

    public var isPaused: Bool {
        condition.lock()
        defer { condition.unlock() }
        return paused
    }

    public func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func toggle() -> Bool {
        condition.lock()
        paused.toggle()
        let value = paused
        condition.broadcast()
        condition.unlock()
        return value
    }

    public func requestStop() {
        condition.lock()
        stopped = true
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func reset() {
        condition.lock()
        stopped = false
        paused = false
        condition.unlock()
    }

    /// 暂停时阻塞等待恢复/停止；若已停止或外部 shouldStop 为 true，返回 false 表示应中止。
    public func waitIfPaused(shouldStop: () -> Bool = { false }) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while paused && !stopped {
            if shouldStop() {
                return false
            }
            _ = condition.wait(until: Date().addingTimeInterval(0.15))
        }
        return !stopped && !shouldStop()
    }
}
