import Foundation

/// 运行中用户补充指令队列项（FIFO）：带时间戳与来源（voice/text/legacy）。
public struct PendingSteeringItem: Codable, Equatable, Sendable {
    public var text: String
    public var queuedAt: Date
    public var source: String

    public init(text: String, queuedAt: Date = Date(), source: String = "voice") {
        self.text = text
        self.queuedAt = queuedAt
        self.source = source
    }
}

/// 任务执行检查点：每步执行后自动保存完整断点，用于重启/停止/出错后从下一步继续（不重复已完成步骤）。
/// 任务轮数预算：Int.max 表示不设上限，直到模型输出 done（或用户停止/画面无变化暂停）。
public enum TaskStepBudget {
    public static let unlimited = Int.max

    public static func isUnlimited(_ maxSteps: Int) -> Bool {
        maxSteps >= unlimited / 2
    }

    public static func progressText(step: Int, maxSteps: Int) -> String {
        isUnlimited(maxSteps) ? "第 \(step) 轮（无上限）" : "第 \(step)/\(maxSteps) 轮"
    }

    public static func stepCountText(step: Int, maxSteps: Int) -> String {
        isUnlimited(maxSteps) ? "\(step)/∞ 步" : "\(step)/\(maxSteps) 步"
    }

    public static func limitText(_ maxSteps: Int) -> String {
        isUnlimited(maxSteps) ? "无上限" : "\(maxSteps)"
    }
}

public struct TaskCheckpoint: Codable, Equatable, Sendable {
    public static let statusRunning = "running"
    public static let statusPaused = "paused"
    public static let statusInterrupted = "interrupted"
    public static let statusStopped = "stopped"
    public static let statusFailed = "failed"
    public static let statusBlocked = "blocked"
    public static let statusMaxSteps = "max_steps"
    public static let statusCompleted = "completed"

    public var id: String
    /// 对应任务记录 id（WorkspaceStore TaskRecord）。
    public var taskID: UUID?
    public var prompt: String
    /// 已完成轮数（1-based 已完成步数，例如 2 表示第 1、2 步已完成）。
    public var step: Int
    /// 下一步索引（1-based，恢复从这里开始；等于 step+1）。
    public var nextStep: Int
    /// 总步数预算（maxSteps；恢复不重置已用步数）。
    public var totalSteps: Int
    /// 模型对话/每步动作与结果摘要（SessionHistory 裁剪后的文本行）。
    public var history: [String]
    /// 本地滚动多轮会话（文本，不含截图）；旧检查点缺省为空并从 history 兼容导入。
    public var conversation: [ConversationEntry]
    public var lastActionSummary: String
    /// 运行中排队但尚未注入模型的用户补充指令。
    public var pendingSteering: String?
    /// 运行中 FIFO 补充指令队列（与 pendingSteering 同步，pendingSteering 始终为最后一项；旧 JSON 仅含 pendingSteering 时自动迁移为单项）。
    public var pendingSteeringItems: [PendingSteeringItem]
    /// 任务来源："voice" 表示语音发起/语音轮次（决定 voice_only TTS 策略）；旧 JSON 缺省视为 text。
    public var taskOrigin: String?
    /// 关联笔记 id（任务列表/恢复时保留）。
    public var linkedNoteIDs: [UUID]
    /// 原任务 dry-run 配置。
    public var dryRun: Bool
    /// 原任务安全复核配置上下文（恢复时尽量沿用）。
    public var autoSafetyReviewEnabled: Bool?
    public var safetyReviewStrictness: String?
    public var confirmationTimeoutSeconds: Double?
    /// running/paused/interrupted/stopped/failed/blocked/max_steps/completed
    public var status: String
    public var wasPaused: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        prompt: String,
        step: Int = 0,
        totalSteps: Int = 1,
        history: [String] = [],
        lastActionSummary: String = "",
        wasPaused: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        taskID: UUID? = nil,
        nextStep: Int? = nil,
        pendingSteering: String? = nil,
        pendingSteeringItems: [PendingSteeringItem] = [],
        taskOrigin: String? = nil,
        linkedNoteIDs: [UUID] = [],
        dryRun: Bool = false,
        autoSafetyReviewEnabled: Bool? = nil,
        safetyReviewStrictness: String? = nil,
        confirmationTimeoutSeconds: Double? = nil,
        status: String? = nil,
        conversation: [ConversationEntry] = []
    ) {
        self.id = id
        self.taskID = taskID
        self.prompt = prompt
        self.step = max(0, step)
        self.nextStep = nextStep ?? max(1, max(0, step) + 1)
        self.totalSteps = max(1, totalSteps)
        self.history = history
        self.conversation = conversation
        self.lastActionSummary = lastActionSummary
        let cleanedItems = pendingSteeringItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let legacyText = pendingSteering?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let legacyText, !legacyText.isEmpty {
            if let last = cleanedItems.last, last.text == legacyText {
                self.pendingSteeringItems = cleanedItems
            } else {
                self.pendingSteeringItems = [PendingSteeringItem(text: legacyText, queuedAt: updatedAt, source: taskOrigin == "voice" ? "voice" : "legacy")]
            }
            self.pendingSteering = legacyText
        } else if !cleanedItems.isEmpty {
            self.pendingSteeringItems = cleanedItems
            self.pendingSteering = cleanedItems.last?.text
        } else {
            self.pendingSteeringItems = []
            self.pendingSteering = nil
        }
        self.taskOrigin = taskOrigin
        self.linkedNoteIDs = linkedNoteIDs
        self.dryRun = dryRun
        self.autoSafetyReviewEnabled = autoSafetyReviewEnabled
        self.safetyReviewStrictness = safetyReviewStrictness
        self.confirmationTimeoutSeconds = confirmationTimeoutSeconds
        self.status = status ?? (wasPaused ? TaskCheckpoint.statusPaused : TaskCheckpoint.statusRunning)
        self.wasPaused = wasPaused
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, taskID, prompt, step, nextStep, totalSteps, history, conversation, lastActionSummary,
             pendingSteering, pendingSteeringItems, taskOrigin, linkedNoteIDs, dryRun, autoSafetyReviewEnabled,
             safetyReviewStrictness, confirmationTimeoutSeconds, status, wasPaused,
             createdAt, updatedAt
    }

    public var speechOrigin: SpeechTaskOrigin {
        taskOrigin == SpeechTaskOrigin.voice.rawValue ? .voice : .text
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(taskID, forKey: .taskID)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(step, forKey: .step)
        try c.encode(nextStep, forKey: .nextStep)
        try c.encode(totalSteps, forKey: .totalSteps)
        try c.encode(history, forKey: .history)
        if !conversation.isEmpty {
            try c.encode(conversation, forKey: .conversation)
        }
        try c.encode(lastActionSummary, forKey: .lastActionSummary)
        // 直接赋值 pendingSteering（旧路径）时视为覆盖队列；队列路径需同步把 pendingSteering 设为末项。
        let legacyText = pendingSteering?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveItems: [PendingSteeringItem]
        if let legacyText, !legacyText.isEmpty {
            if let last = pendingSteeringItems.last, last.text == legacyText {
                effectiveItems = pendingSteeringItems
            } else {
                effectiveItems = [PendingSteeringItem(text: legacyText, queuedAt: updatedAt, source: taskOrigin == "voice" ? "voice" : "legacy")]
            }
        } else {
            effectiveItems = []
        }
        try c.encode(effectiveItems.isEmpty ? nil : effectiveItems.last?.text, forKey: .pendingSteering)
        try c.encode(effectiveItems, forKey: .pendingSteeringItems)
        try c.encodeIfPresent(taskOrigin, forKey: .taskOrigin)
        try c.encode(linkedNoteIDs, forKey: .linkedNoteIDs)
        try c.encode(dryRun, forKey: .dryRun)
        try c.encodeIfPresent(autoSafetyReviewEnabled, forKey: .autoSafetyReviewEnabled)
        try c.encodeIfPresent(safetyReviewStrictness, forKey: .safetyReviewStrictness)
        try c.encodeIfPresent(confirmationTimeoutSeconds, forKey: .confirmationTimeoutSeconds)
        try c.encode(status, forKey: .status)
        try c.encode(wasPaused, forKey: .wasPaused)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        taskID = try c.decodeIfPresent(UUID.self, forKey: .taskID)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        step = max(0, try c.decodeIfPresent(Int.self, forKey: .step) ?? 0)
        totalSteps = max(1, try c.decodeIfPresent(Int.self, forKey: .totalSteps) ?? 1)
        nextStep = try c.decodeIfPresent(Int.self, forKey: .nextStep) ?? max(1, step + 1)
        history = try c.decodeIfPresent([String].self, forKey: .history) ?? []
        conversation = try c.decodeIfPresent([ConversationEntry].self, forKey: .conversation) ?? []
        lastActionSummary = try c.decodeIfPresent(String.self, forKey: .lastActionSummary) ?? ""
        let decodedPending = try c.decodeIfPresent(String.self, forKey: .pendingSteering)
        let decodedItems = try c.decodeIfPresent([PendingSteeringItem].self, forKey: .pendingSteeringItems) ?? []
        let cleanedItems = decodedItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let decodedLegacy = decodedPending?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decodedLegacy, !decodedLegacy.isEmpty {
            if let last = cleanedItems.last, last.text == decodedLegacy {
                pendingSteeringItems = cleanedItems
            } else {
                pendingSteeringItems = [PendingSteeringItem(text: decodedLegacy, queuedAt: Date(), source: "legacy")]
            }
            pendingSteering = decodedLegacy
        } else if !cleanedItems.isEmpty {
            pendingSteeringItems = cleanedItems
            pendingSteering = cleanedItems.last?.text
        } else {
            pendingSteeringItems = []
            pendingSteering = nil
        }
        taskOrigin = try c.decodeIfPresent(String.self, forKey: .taskOrigin)
        linkedNoteIDs = try c.decodeIfPresent([UUID].self, forKey: .linkedNoteIDs) ?? []
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        autoSafetyReviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSafetyReviewEnabled)
        safetyReviewStrictness = try c.decodeIfPresent(String.self, forKey: .safetyReviewStrictness)
        confirmationTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .confirmationTimeoutSeconds)
        wasPaused = try c.decodeIfPresent(Bool.self, forKey: .wasPaused) ?? false
        if let decodedStatus = try c.decodeIfPresent(String.self, forKey: .status) {
            status = decodedStatus
        } else {
            status = wasPaused ? TaskCheckpoint.statusPaused : TaskCheckpoint.statusInterrupted
        }
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public var remainingSteps: Int {
        max(0, totalSteps - step)
    }

    public var nextStartStep: Int {
        max(1, step + 1)
    }

    public var isRecoverable: Bool {
        status != TaskCheckpoint.statusCompleted
    }

    public var resumeSummary: String {
        if TaskStepBudget.isUnlimited(totalSteps) {
            if wasPaused || status == TaskCheckpoint.statusPaused {
                return "上次任务在暂停时被中断，已保存到第 \(step) 步；点击恢复将从第 \(nextStartStep) 步继续（轮数无上限）。"
            }
            return "上次任务意外中断，已保存到第 \(step) 步；点击恢复将从第 \(nextStartStep) 步继续（轮数无上限）。"
        }
        if status == TaskCheckpoint.statusMaxSteps || step >= totalSteps {
            return "上次任务已达到最大步数 \(step)/\(totalSteps)；点击恢复将扩展步数预算并从第 \(nextStartStep) 步继续。"
        }
        if wasPaused || status == TaskCheckpoint.statusPaused {
            return "上次任务在暂停时被中断，已保存到第 \(step)/\(totalSteps) 步；点击恢复将从第 \(nextStartStep) 步继续。"
        }
        return "上次任务意外中断，已保存到第 \(step)/\(totalSteps) 步；点击恢复将从第 \(nextStartStep) 步继续。"
    }

    public var statusDisplayName: String {
        switch status {
        case TaskCheckpoint.statusRunning: return "运行中"
        case TaskCheckpoint.statusPaused: return "已暂停"
        case TaskCheckpoint.statusInterrupted: return "已中断"
        case TaskCheckpoint.statusStopped: return "已停止"
        case TaskCheckpoint.statusFailed: return "出错"
        case TaskCheckpoint.statusBlocked: return "安全阻断"
        case TaskCheckpoint.statusMaxSteps: return "达到上限"
        case TaskCheckpoint.statusCompleted: return "已完成"
        default: return status
        }
    }
}

/// 断点存储：所有任务检查点保存在一个 JSON 文件（原子写）；兼容旧版单 checkpoint JSON 与损坏文件回退。
public final class TaskCheckpointStore {
    public let path: String
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.checkpoint")
    private static let maxCheckpoints = 200

    private struct CheckpointFile: Codable {
        var version: Int
        var checkpoints: [TaskCheckpoint]
    }

    public init(path: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        if let path {
            self.path = path
        } else if let envPath = env["SKYDIVE_CHECKPOINT"], !envPath.isEmpty {
            self.path = envPath
        } else if let workspace = env["SKYDIVE_WORKSPACE"], !workspace.isEmpty {
            self.path = (workspace as NSString).deletingLastPathComponent + "/checkpoint.json"
        } else {
            LegacyDataMigration.migrateIfNeeded()
            let defaultPath = AppPaths.homeDirectory + "/.local/share/skydive-re/checkpoint.json"
            self.path = LegacyDataMigration.readablePath(
                new: defaultPath,
                legacy: LegacyDataMigration.legacyDataPath("checkpoint.json")
            )
        }
    }

    /// 兼容旧调用：返回最近更新的一条可恢复检查点。
    public static func read(from path: String) -> TaskCheckpoint? {
        let all = readAll(from: path)
        return all.filter { $0.isRecoverable }.sorted { $0.updatedAt > $1.updatedAt }.first
    }

    public static func readAll(from path: String) -> [TaskCheckpoint] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let wrapper = try? decoder.decode(CheckpointFile.self, from: data) {
            return wrapper.checkpoints
        }
        if let array = try? decoder.decode([TaskCheckpoint].self, from: data) {
            return array
        }
        // 旧版单检查点格式兼容。
        if let single = try? decoder.decode(TaskCheckpoint.self, from: data) {
            return [single]
        }
        // 损坏文件安全回退为空，不崩溃。
        return []
    }

    public func all() -> [TaskCheckpoint] {
        queue.sync {
            // 同一秒内多次保存时 updatedAt 可能相同；按文件内顺序（后保存者优先）做稳定 tie-break。
            let all = TaskCheckpointStore.readAll(from: path)
            return all.enumerated().sorted { lhs, rhs in
                if lhs.element.updatedAt != rhs.element.updatedAt { return lhs.element.updatedAt > rhs.element.updatedAt }
                return lhs.offset > rhs.offset
            }.map { $0.element }
        }
    }

    public func load() -> TaskCheckpoint? {
        queue.sync {
            let all = TaskCheckpointStore.readAll(from: path)
            return all.enumerated().filter { $0.element.isRecoverable }.sorted { lhs, rhs in
                if lhs.element.updatedAt != rhs.element.updatedAt { return lhs.element.updatedAt > rhs.element.updatedAt }
                return lhs.offset > rhs.offset
            }.first?.element
        }
    }

    public func load(id: String) -> TaskCheckpoint? {
        queue.sync {
            TaskCheckpointStore.readAll(from: path).first { $0.id == id }
        }
    }

    public func load(forTaskID taskID: UUID) -> TaskCheckpoint? {
        queue.sync {
            let all = TaskCheckpointStore.readAll(from: path)
            if let byTask = all.filter({ $0.taskID == taskID }).sorted(by: { $0.updatedAt > $1.updatedAt }).first {
                return byTask
            }
            return all.first { $0.id == taskID.uuidString }
        }
    }

    public func save(_ checkpoint: TaskCheckpoint) {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            all.removeAll { cp in
                cp.id == checkpoint.id || (checkpoint.taskID != nil && cp.taskID == checkpoint.taskID)
            }
            all.append(checkpoint)
            if all.count > TaskCheckpointStore.maxCheckpoints {
                all = Array(all.sorted { $0.updatedAt > $1.updatedAt }.prefix(TaskCheckpointStore.maxCheckpoints))
            }
            persist(all)
        }
    }

    public func remove(id: String) {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            all.removeAll { $0.id == id }
            persist(all)
        }
    }

    public func remove(forTaskID taskID: UUID) {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            all.removeAll { $0.taskID == taskID || $0.id == taskID.uuidString }
            persist(all)
        }
    }

    public func clear() {
        queue.sync {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    public var hasRecoverable: Bool {
        load() != nil
    }

    /// 应用启动/加载时把遗留的 running 检查点标记为 interrupted（不静默丢）。
    @discardableResult
    public func markRunningInterrupted() -> Int {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            var changed = 0
            for idx in all.indices where all[idx].status == TaskCheckpoint.statusRunning {
                all[idx].status = TaskCheckpoint.statusInterrupted
                all[idx].wasPaused = false
                all[idx].updatedAt = Date()
                changed += 1
            }
            if changed > 0 { persist(all) }
            return changed
        }
    }

    @discardableResult
    public func markInterrupted(forTaskID taskID: UUID) -> Bool {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            var changed = false
            for idx in all.indices where all[idx].taskID == taskID || all[idx].id == taskID.uuidString {
                if all[idx].status == TaskCheckpoint.statusRunning {
                    all[idx].status = TaskCheckpoint.statusInterrupted
                    all[idx].wasPaused = false
                    all[idx].updatedAt = Date()
                    changed = true
                }
            }
            if changed { persist(all) }
            return changed
        }
    }

    /// 准备恢复：保留已完成步数/历史/steering/笔记关联；达到 maxSteps 时按扩展步数追加预算。
    public func prepareResume(id: String? = nil, taskID: UUID? = nil, extendSteps: Int = 5) -> TaskCheckpoint? {
        queue.sync {
            var all = TaskCheckpointStore.readAll(from: path)
            let index: Int?
            if let id {
                index = all.firstIndex { $0.id == id || $0.taskID?.uuidString == id }
            } else if let taskID {
                index = all.firstIndex { $0.taskID == taskID }
            } else {
                index = all.enumerated().filter { $0.element.isRecoverable }.max { $0.element.updatedAt < $1.element.updatedAt }?.offset
            }
            guard let idx = index else { return nil }
            guard all[idx].isRecoverable else { return nil }
            var cp = all[idx]
            if cp.step >= cp.totalSteps || cp.status == TaskCheckpoint.statusMaxSteps {
                let extra = max(1, extendSteps)
                cp.totalSteps = cp.step + extra
            }
            cp.nextStep = cp.step + 1
            cp.status = TaskCheckpoint.statusRunning
            cp.wasPaused = false
            cp.updatedAt = Date()
            all[idx] = cp
            persist(all)
            return cp
        }
    }

    private func persist(_ checkpoints: [TaskCheckpoint]) {
        do {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(CheckpointFile(version: 1, checkpoints: checkpoints))
            try data.write(to: url, options: .atomic)
        } catch {
            // 写检查点失败不得导致任务崩溃；继续执行。
        }
    }
}
