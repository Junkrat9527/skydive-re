import Foundation

/// 本地任务队列项状态（clean-room 本地状态机，不冒充官方任务库）。
public enum TaskQueueStatus: String, Codable, Equatable, Sendable {
    case queued
    case running
    case paused
    case stopped
    case blocked
    case completed
    case failed
    case cancelled
    case dismissed
}

/// 本地排队任务：记录提示词、断点关联、步数、结果/错误与暂停原因，切换任务不丢上下文。
public struct QueuedTask: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var prompt: String
    public var status: TaskQueueStatus
    public var dryRun: Bool
    public var steps: Int
    public var maxSteps: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var pauseReason: String?
    public var errorMessage: String?
    public var resultSummary: String
    /// 对应 TaskCheckpoint.id（恢复/断点记录）。
    public var checkpointID: String?
    /// 对应 WorkspaceStore TaskRecord.id。
    public var workspaceTaskID: UUID?
    /// 发起时的画布标识（便于切换任务时恢复画布；nil 表示默认当前）。
    public var canvasID: String?
    /// 发起时画布的独立窗口几何（可选；用于切换/恢复任务时还原窗口位置尺寸）。
    public var canvasGeometry: CanvasGeometry?
    /// 被恢复/切回次数。
    public var resumeCount: Int

    public init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        status: TaskQueueStatus = .queued,
        dryRun: Bool = false,
        steps: Int = 0,
        maxSteps: Int = 1,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        pauseReason: String? = nil,
        errorMessage: String? = nil,
        resultSummary: String = "",
        checkpointID: String? = nil,
        workspaceTaskID: UUID? = nil,
        canvasID: String? = nil,
        canvasGeometry: CanvasGeometry? = nil,
        resumeCount: Int = 0
    ) {
        self.id = id
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = cleanedTitle.isEmpty ? String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24)) : String(cleanedTitle.prefix(80))
        self.prompt = prompt
        self.status = status
        self.dryRun = dryRun
        self.steps = max(0, steps)
        self.maxSteps = max(1, maxSteps)
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.pauseReason = pauseReason
        self.errorMessage = errorMessage
        self.resultSummary = resultSummary
        self.checkpointID = checkpointID
        self.workspaceTaskID = workspaceTaskID
        self.canvasID = canvasID
        self.canvasGeometry = canvasGeometry
        self.resumeCount = max(0, resumeCount)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, prompt, status, dryRun, steps, maxSteps, createdAt, updatedAt, startedAt, finishedAt,
             pauseReason, errorMessage, resultSummary, checkpointID, workspaceTaskID, canvasID, canvasGeometry, resumeCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        status = (try? c.decodeIfPresent(TaskQueueStatus.self, forKey: .status)) ?? .queued
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        steps = try c.decodeIfPresent(Int.self, forKey: .steps) ?? 0
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? 1
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        pauseReason = try c.decodeIfPresent(String.self, forKey: .pauseReason)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        resultSummary = try c.decodeIfPresent(String.self, forKey: .resultSummary) ?? ""
        checkpointID = try c.decodeIfPresent(String.self, forKey: .checkpointID)
        workspaceTaskID = try c.decodeIfPresent(UUID.self, forKey: .workspaceTaskID)
        canvasID = try c.decodeIfPresent(String.self, forKey: .canvasID)
        canvasGeometry = try c.decodeIfPresent(CanvasGeometry.self, forKey: .canvasGeometry)
        resumeCount = try c.decodeIfPresent(Int.self, forKey: .resumeCount) ?? 0
        if title.isEmpty, !prompt.isEmpty { title = String(prompt.prefix(24)) }
    }

    public var isActive: Bool { status == .running || status == .paused }
    public var isTerminal: Bool {
        switch status {
        case .completed, .failed, .cancelled, .dismissed: return true
        default: return false
        }
    }
}

/// 纯逻辑本地任务队列状态机：安全单执行（任何时刻最多一个 running），其余顺序排队；
/// 暂停/切换保留断点关联；activate 切任务，dismiss 关闭/取消。
public struct TaskQueueStateMachine: Equatable, Sendable {
    public static let maxTasks = 200
    /// 安全约束：同一时刻只允许一个任务执行，避免两个任务同时抢键鼠。
    public static let safeMaxConcurrent = 1

    public private(set) var tasks: [QueuedTask]
    /// 当前活动任务（running 或 paused；任务结束/取消/关闭后为 nil）。
    public private(set) var activeTaskID: UUID?

    public init(tasks: [QueuedTask] = [], activeTaskID: UUID? = nil) {
        self.tasks = Array(tasks.suffix(TaskQueueStateMachine.maxTasks))
        if let activeTaskID, self.tasks.contains(where: { $0.id == activeTaskID && !$0.isTerminal }) {
            self.activeTaskID = activeTaskID
        } else if let running = self.tasks.first(where: { $0.status == .running }) {
            self.activeTaskID = running.id
        } else if let paused = self.tasks.last(where: { $0.status == .paused }) {
            self.activeTaskID = paused.id
        } else {
            self.activeTaskID = nil
        }
    }

    public var runningTask: QueuedTask? {
        tasks.first { $0.status == .running }
    }

    public var activeTask: QueuedTask? {
        activeTaskID.flatMap { id in tasks.first { $0.id == id } }
    }

    public var queuedTasks: [QueuedTask] {
        tasks.filter { $0.status == .queued }
    }

    public var pendingCount: Int {
        tasks.filter { !$0.isTerminal && $0.status != .running && $0.status != .paused }.count
    }

    public func task(id: UUID) -> QueuedTask? {
        tasks.first { $0.id == id }
    }

    /// 解析任务标识：UUID / 唯一短前缀 / 1-based 序号 / current|active / last / 标题精确匹配。
    public func resolveID(_ raw: String?) -> UUID? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let id = UUID(uuidString: trimmed), tasks.contains(where: { $0.id == id }) { return id }
        let lower = trimmed.lowercased()
        if lower == "current" || lower == "active" || lower == "当前" {
            return activeTask?.id ?? tasks.last(where: { !$0.isTerminal })?.id
        }
        if lower == "last" || lower == "最近" {
            return tasks.last?.id
        }
        if let index = Int(trimmed), index >= 1, index <= tasks.count {
            return tasks[index - 1].id
        }
        if let match = tasks.last(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return match.id
        }
        if lower.count >= 4 {
            let prefixes = tasks.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
            if prefixes.count == 1 { return prefixes[0].id }
        }
        return nil
    }

    @discardableResult
    public mutating func enqueue(
        title: String? = nil,
        prompt: String,
        dryRun: Bool = false,
        maxSteps: Int = 1,
        checkpointID: String? = nil,
        workspaceTaskID: UUID? = nil,
        canvasID: String? = nil,
        canvasGeometry: CanvasGeometry? = nil,
        explicitID: UUID? = nil
    ) -> QueuedTask? {
        let normalizedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPrompt.isEmpty else { return nil }
        // 同一提示词仍在排队/运行时避免重复提交（幂等保护）。
        if let existing = tasks.first(where: { $0.prompt == normalizedPrompt && ($0.status == .queued || $0.status == .running) }) {
            return existing
        }
        let now = Date()
        let task = QueuedTask(
            id: explicitID ?? UUID(),
            title: title ?? String(normalizedPrompt.prefix(24)),
            prompt: normalizedPrompt,
            status: .queued,
            dryRun: dryRun,
            maxSteps: maxSteps,
            createdAt: now,
            updatedAt: now,
            checkpointID: checkpointID,
            workspaceTaskID: workspaceTaskID,
            canvasID: canvasID,
            canvasGeometry: canvasGeometry
        )
        tasks.append(task)
        if tasks.count > TaskQueueStateMachine.maxTasks {
            // 超限时只裁掉最早的终态任务，避免丢活动任务。
            if let index = tasks.firstIndex(where: { $0.isTerminal && $0.id != activeTaskID }) {
                tasks.remove(at: index)
            } else {
                tasks.removeFirst(tasks.count - TaskQueueStateMachine.maxTasks)
            }
        }
        return task
    }

    /// 标记指定任务为 running（安全单执行：若已有其它 running 则拒绝）。
    @discardableResult
    public mutating func markRunning(id: UUID, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        if let running = runningTask, running.id != id { return false }
        guard !tasks[index].isTerminal else { return false }
        tasks[index].status = .running
        tasks[index].startedAt = tasks[index].startedAt ?? now
        tasks[index].updatedAt = now
        tasks[index].finishedAt = nil
        tasks[index].pauseReason = nil
        tasks[index].errorMessage = nil
        activeTaskID = id
        return true
    }

    /// 调度下一条 queued 任务；若当前已有 running 或活动任务处于 paused（避免用户暂停后自动抢跑），返回 nil。
    @discardableResult
    public mutating func startNext(at now: Date = Date(), allowWhenPaused: Bool = false) -> QueuedTask? {
        if runningTask != nil { return nil }
        if let active = activeTask, active.status == .paused, !allowWhenPaused { return nil }
        guard let next = tasks.first(where: { $0.status == .queued }) else { return nil }
        guard markRunning(id: next.id, at: now) else { return nil }
        return task(id: next.id)
    }

    @discardableResult
    public mutating func pause(id: UUID, reason: String? = nil, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].status == .running else { return false }
        tasks[index].status = .paused
        tasks[index].pauseReason = reason
        tasks[index].updatedAt = now
        activeTaskID = id
        return true
    }

    @discardableResult
    public mutating func resume(id: UUID, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        guard tasks[index].status == .paused || tasks[index].status == .stopped || tasks[index].status == .blocked else { return false }
        if let running = runningTask, running.id != id { return false }
        tasks[index].status = .running
        tasks[index].updatedAt = now
        tasks[index].startedAt = tasks[index].startedAt ?? now
        tasks[index].finishedAt = nil
        tasks[index].pauseReason = nil
        tasks[index].resumeCount += 1
        activeTaskID = id
        return true
    }

    @discardableResult
    public mutating func updateProgress(id: UUID, steps: Int? = nil, checkpointID: String? = nil, summary: String? = nil, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        if let steps { tasks[index].steps = max(0, steps) }
        if let checkpointID { tasks[index].checkpointID = checkpointID }
        if let summary { tasks[index].resultSummary = summary }
        tasks[index].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func finish(id: UUID, status: TaskQueueStatus, summary: String = "", error: String? = nil, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        switch status {
        case .completed, .failed, .stopped, .blocked, .cancelled, .dismissed:
            break
        default:
            return false
        }
        tasks[index].status = status
        tasks[index].updatedAt = now
        tasks[index].finishedAt = now
        if !summary.isEmpty { tasks[index].resultSummary = String(summary.prefix(500)) }
        tasks[index].errorMessage = error.map { String($0.prefix(500)) }
        if activeTaskID == id { activeTaskID = nil }
        return true
    }

    @discardableResult
    public mutating func cancel(id: UUID, reason: String? = nil, at now: Date = Date()) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        if tasks[index].isTerminal { return false }
        return finish(id: id, status: .cancelled, summary: reason ?? "", at: now)
    }

    /// 激活/切换到指定任务：若另一任务正在运行，先将其暂停（保留断点），再启动目标任务。
    @discardableResult
    public mutating func activate(id: UUID, at now: Date = Date()) -> QueuedTask? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        if tasks[index].status == .running {
            activeTaskID = id
            return tasks[index]
        }
        guard !tasks[index].isTerminal, tasks[index].status != .dismissed else { return nil }
        if let running = runningTask, running.id != id,
           let runningIndex = tasks.firstIndex(where: { $0.id == running.id }) {
            tasks[runningIndex].status = .paused
            tasks[runningIndex].pauseReason = "已切换到任务 \(tasks[index].title)"
            tasks[runningIndex].updatedAt = now
        }
        guard markRunning(id: id, at: now) else { return nil }
        if tasks[index].resumeCount > 0 || tasks[index].startedAt != nil {
            tasks[index].resumeCount += 1
        }
        return task(id: id)
    }

    /// 关闭/取消任务：活动任务 -> cancelled；已完成等终态 -> dismissed；排队任务 -> cancelled。
    @discardableResult
    public mutating func dismiss(id: UUID, at now: Date = Date()) -> QueuedTask? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let status: TaskQueueStatus
        if tasks[index].isTerminal {
            status = .dismissed
            tasks[index].status = status
            tasks[index].updatedAt = now
            if activeTaskID == id { activeTaskID = nil }
        } else {
            _ = finish(id: id, status: .cancelled, summary: "任务已关闭", at: now)
        }
        return task(id: id)
    }

    public var currentSummary: String {
        if let active = activeTask {
            return "活动任务：\(active.title) [\(active.status.rawValue)]，排队 \(pendingCount) 项"
        }
        if let running = runningTask {
            return "运行中：\(running.title)，排队 \(pendingCount) 项"
        }
        return "队列空闲，排队 \(pendingCount) 项"
    }
}

/// 本地任务队列 JSON 持久化（默认 `~/.local/share/skydive-re/task_queue.json`，可用 SKYDIVE_TASK_QUEUE 覆盖）。
public final class TaskQueueStore {
    public let path: String
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.task-queue")

    public init(path: String? = nil, fileManager: FileManager = .default) {
        let env = ProcessInfo.processInfo.environment["SKYDIVE_TASK_QUEUE"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved = path ?? (env.isEmpty ? (AppPaths.homeDirectory + "/.local/share/skydive-re/task_queue.json") : env)
        self.path = (resolved as NSString).expandingTildeInPath
        self.fileManager = fileManager
    }

    public func load() -> TaskQueueStateMachine {
        queue.sync { loadUnlocked() }
    }

    private func loadUnlocked() -> TaskQueueStateMachine {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return TaskQueueStateMachine() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        struct Payload: Codable {
            var tasks: [QueuedTask]
            var activeTaskID: UUID?
        }
        guard let payload = try? decoder.decode(Payload.self, from: data) else {
            // 兼容直接存 tasks 数组。
            if let items = try? decoder.decode([QueuedTask].self, from: data) {
                return TaskQueueStateMachine(tasks: items)
            }
            return TaskQueueStateMachine()
        }
        return TaskQueueStateMachine(tasks: payload.tasks, activeTaskID: payload.activeTaskID)
    }

    @discardableResult
    public func save(_ state: TaskQueueStateMachine) -> Bool {
        queue.sync {
            struct Payload: Codable {
                var tasks: [QueuedTask]
                var activeTaskID: UUID?
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = Payload(tasks: state.tasks, activeTaskID: state.activeTaskID)
            guard let data = try? encoder.encode(payload) else { return false }
            let url = URL(fileURLWithPath: path)
            do {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
        }
    }

    public func reset() {
        queue.sync { try? fileManager.removeItem(atPath: path) }
    }
}

public struct TaskQueueActionResult: Equatable, Sendable {
    public let ok: Bool
    public let message: String
    public let task: QueuedTask?

    public init(ok: Bool, message: String, task: QueuedTask? = nil) {
        self.ok = ok
        self.message = message
        self.task = task
    }
}

/// 执行器/UI 与本地任务队列交互的抽象。
public protocol TaskQueueActionHandling: AnyObject {
    func activateTask(id: String) -> TaskQueueActionResult
    func dismissTask(id: String) -> TaskQueueActionResult
}
