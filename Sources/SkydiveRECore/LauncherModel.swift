import Foundation

/// Launcher 历史列表项：由工作区任务 + 可恢复断点映射而来（纯数据，便于离线自测）。
public struct LauncherTaskItem: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let task: String
    public let status: String
    public let statusDisplayName: String
    public let createdAt: Date
    public let updatedAt: Date
    public let dryRun: Bool
    public let steps: Int
    public let maxSteps: Int
    public let summary: String
    public let recoverable: Bool
    public let checkpointStatus: String?
    public let checkpointStatusDisplayName: String?
    public let checkpointStep: Int?
    public let checkpointTotalSteps: Int?

    public var reusePrompt: String {
        task.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var subtitle: String {
        var parts: [String] = [statusDisplayName, TaskStepBudget.stepCountText(step: steps, maxSteps: maxSteps)]
        if dryRun { parts.append("演练") }
        if recoverable, let cpStatus = checkpointStatusDisplayName {
            let stepText = TaskStepBudget.stepCountText(step: checkpointStep ?? stepOrZero, maxSteps: checkpointTotalSteps ?? max(1, maxSteps))
            parts.append("可恢复 · 断点 \(cpStatus) \(stepText)")
        }
        return parts.joined(separator: " · ")
    }

    private var stepOrZero: Int { max(0, steps) }
}

public enum LauncherFilter: String, CaseIterable, Sendable {
    case all
    case recent
    case recoverable
    case completed

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .recent: return "最近"
        case .recoverable: return "可恢复"
        case .completed: return "已完成"
        }
    }
}

/// Launcher 命令（面板按钮、菜单/快捷键复用同一套语义）。
public enum LauncherCommand: Equatable, Sendable {
    case newTask
    case fillPrompt(String)
    case rerunPrompt(String)
    case resumeTask(UUID)
    case openNotes
    case openHistory
    case openSettings
    case openPermissions
    case close
}

public enum LauncherHistoryModel {
    public static let recentLimit = 20

    public static func statusDisplayName(for status: String) -> String {
        switch status {
        case "completed": return "已完成"
        case "running": return "运行中"
        case "interrupted": return "已中断"
        case "stopped": return "已停止"
        case "paused": return "已暂停"
        case "failed", "error": return "出错"
        case "blocked": return "安全阻断"
        case "max_steps": return "达到上限"
        case "": return "未知"
        default: return status
        }
    }

    /// 任务记录 + 检查点 → 按更新时间倒序的 Launcher 项；同一任务只取最新可恢复断点。
    public static func map(tasks: [TaskRecord], checkpoints: [TaskCheckpoint]) -> [LauncherTaskItem] {
        var latestCheckpoint: [UUID: TaskCheckpoint] = [:]
        for cp in checkpoints where cp.isRecoverable {
            guard let taskID = checkpointTaskID(cp, tasks: tasks) else { continue }
            if let existing = latestCheckpoint[taskID], existing.updatedAt >= cp.updatedAt { continue }
            latestCheckpoint[taskID] = cp
        }
        return tasks.map { record in
            let cp = latestCheckpoint[record.id]
            return LauncherTaskItem(
                id: record.id,
                task: record.task,
                status: record.status,
                statusDisplayName: statusDisplayName(for: record.status),
                createdAt: record.createdAt,
                updatedAt: record.updatedAt,
                dryRun: record.dryRun,
                steps: record.steps,
                maxSteps: record.maxSteps,
                summary: record.summary,
                recoverable: cp != nil,
                checkpointStatus: cp?.status,
                checkpointStatusDisplayName: cp?.statusDisplayName,
                checkpointStep: cp?.step,
                checkpointTotalSteps: cp?.totalSteps
            )
        }.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func checkpointTaskID(_ cp: TaskCheckpoint, tasks: [TaskRecord]) -> UUID? {
        if let taskID = cp.taskID { return taskID }
        if let uuid = UUID(uuidString: cp.id), tasks.contains(where: { $0.id == uuid }) { return uuid }
        return nil
    }

    /// 搜索（任务正文/状态/摘要，大小写不敏感）+ 过滤（全部/最近/可恢复/已完成）。
    public static func filter(
        _ items: [LauncherTaskItem],
        query: String,
        filter: LauncherFilter,
        recentLimit: Int = LauncherHistoryModel.recentLimit
    ) -> [LauncherTaskItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = items
        if !needle.isEmpty {
            result = result.filter { item in
                item.task.lowercased().contains(needle)
                    || item.summary.lowercased().contains(needle)
                    || item.statusDisplayName.lowercased().contains(needle)
                    || item.status.lowercased().contains(needle)
            }
        }
        switch filter {
        case .all:
            break
        case .recent:
            result = Array(result.prefix(max(0, recentLimit)))
        case .recoverable:
            result = result.filter { $0.recoverable }
        case .completed:
            result = result.filter { $0.status == "completed" }
        }
        return result
    }

    public static func query(
        tasks: [TaskRecord],
        checkpoints: [TaskCheckpoint],
        query: String = "",
        filter: LauncherFilter = .all,
        recentLimit: Int = LauncherHistoryModel.recentLimit
    ) -> [LauncherTaskItem] {
        let all = map(tasks: tasks, checkpoints: checkpoints)
        return Self.filter(all, query: query, filter: filter, recentLimit: recentLimit)
    }

    /// 空状态友好提示（区分从未有任务、搜索无结果、过滤无结果）。
    public static func emptyStateMessage(query: String, filter: LauncherFilter, totalCount: Int) -> String {
        if totalCount == 0 {
            return "还没有任务历史。输入一个任务开始第一次运行，或点击“新建任务”。"
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "没有找到匹配“\(trimmed)”的任务，试试其他关键词。"
        }
        switch filter {
        case .all:
            return "还没有任务历史。输入一个任务开始第一次运行，或点击“新建任务”。"
        case .recent:
            return "暂无最近任务。"
        case .recoverable:
            return "当前没有可恢复的断点任务。"
        case .completed:
            return "还没有已完成的任务。"
        }
    }

    /// 点击“填入”只复用提示词到 Composer，不自动运行。
    public static func fillCommand(for item: LauncherTaskItem) -> LauncherCommand {
        .fillPrompt(item.reusePrompt)
    }

    /// 点击“重跑”把提示词填入 Composer 并立即开始任务（沿用当前 Dry-run 设置）。
    public static func rerunCommand(for item: LauncherTaskItem) -> LauncherCommand {
        .rerunPrompt(item.reusePrompt)
    }

    /// 仅可恢复断点任务显示“恢复”。
    public static func resumeCommand(for item: LauncherTaskItem) -> LauncherCommand? {
        guard item.recoverable else { return nil }
        return .resumeTask(item.id)
    }

    public static func subtitle(for item: LauncherTaskItem, timeText: String) -> String {
        var parts: [String] = [item.statusDisplayName, TaskStepBudget.stepCountText(step: item.steps, maxSteps: item.maxSteps), timeText]
        if item.dryRun { parts.append("演练") }
        if item.recoverable {
            let stepText = TaskStepBudget.stepCountText(step: item.checkpointStep ?? 0, maxSteps: item.checkpointTotalSteps ?? max(1, item.maxSteps))
            parts.append("可恢复 · 断点 \(item.checkpointStatusDisplayName ?? "") \(stepText)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
