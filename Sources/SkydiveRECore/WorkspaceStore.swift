import Foundation

public struct TaskRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var task: String
    public var createdAt: Date
    public var updatedAt: Date
    public var status: String
    public var dryRun: Bool
    public var steps: Int
    public var maxSteps: Int
    public var summary: String
    /// 关联笔记 id（任务列表/恢复时保留）。
    public var noteIDs: [UUID]

    public init(
        id: UUID = UUID(),
        task: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        status: String = "running",
        dryRun: Bool = true,
        steps: Int = 0,
        maxSteps: Int = 1,
        summary: String = "",
        noteIDs: [UUID] = []
    ) {
        self.id = id
        self.task = task
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.status = status
        self.dryRun = dryRun
        self.steps = steps
        self.maxSteps = maxSteps
        self.summary = summary
        self.noteIDs = noteIDs
    }

    private enum CodingKeys: String, CodingKey {
        case id, task, createdAt, updatedAt, status, dryRun, steps, maxSteps, summary, noteIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        task = try c.decodeIfPresent(String.self, forKey: .task) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "completed"
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? true
        steps = try c.decodeIfPresent(Int.self, forKey: .steps) ?? 0
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? 1
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        noteIDs = try c.decodeIfPresent([UUID].self, forKey: .noteIDs) ?? []
    }
}

public struct NoteRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date
    /// 对应 Markdown 文件名（notes 目录内，仅文件名不含路径）。
    public var fileName: String?
    /// 关联任务 id（可空）。
    public var taskID: UUID?
    /// 是否全局选中注入模型上下文。
    public var includeInContext: Bool

    public init(
        id: UUID = UUID(),
        title: String = "新笔记",
        body: String = "",
        updatedAt: Date = Date(),
        createdAt: Date? = nil,
        fileName: String? = nil,
        taskID: UUID? = nil,
        includeInContext: Bool = false
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.createdAt = createdAt ?? updatedAt
        self.updatedAt = updatedAt
        self.fileName = fileName
        self.taskID = taskID
        self.includeInContext = includeInContext
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, body, createdAt, updatedAt, fileName, taskID, includeInContext
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "新笔记"
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? updatedAt
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        taskID = try c.decodeIfPresent(UUID.self, forKey: .taskID)
        includeInContext = try c.decodeIfPresent(Bool.self, forKey: .includeInContext) ?? false
    }
}

public struct FeedbackRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var message: String
    public var createdAt: Date

    public init(id: UUID = UUID(), message: String, createdAt: Date = Date()) {
        self.id = id
        self.message = message
        self.createdAt = createdAt
    }
}

public struct AuditRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var kind: String
    public var message: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), kind: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.message = message
    }
}

public struct WorkspaceState: Codable, Equatable, Sendable {
    public var tasks: [TaskRecord] = []
    public var notes: [NoteRecord] = []
    public var feedback: [FeedbackRecord] = []
    public var audit: [AuditRecord] = []
    /// Composer 未发送草稿（任务输入草稿；原子随 state.json 持久化，重启恢复）。
    public var composerDraft: String = ""
    /// 笔记文件库迁移版本：0=旧 state.json 内嵌笔记；>=1=notes 目录 Markdown 为源（state.notes 仅作镜像）。
    public var notesVersion: Int = 0

    public init(
        tasks: [TaskRecord] = [],
        notes: [NoteRecord] = [],
        feedback: [FeedbackRecord] = [],
        audit: [AuditRecord] = [],
        notesVersion: Int = 0,
        composerDraft: String = ""
    ) {
        self.tasks = tasks
        self.notes = notes
        self.feedback = feedback
        self.audit = audit
        self.notesVersion = notesVersion
        self.composerDraft = composerDraft
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try c.decodeIfPresent([TaskRecord].self, forKey: .tasks) ?? []
        notes = try c.decodeIfPresent([NoteRecord].self, forKey: .notes) ?? []
        feedback = try c.decodeIfPresent([FeedbackRecord].self, forKey: .feedback) ?? []
        audit = try c.decodeIfPresent([AuditRecord].self, forKey: .audit) ?? []
        notesVersion = try c.decodeIfPresent(Int.self, forKey: .notesVersion) ?? 0
        composerDraft = try c.decodeIfPresent(String.self, forKey: .composerDraft) ?? ""
    }
}

/// 本地任务/笔记/反馈/审计持久化（JSON 原子写 + 笔记 Markdown 文件库；不含截图与密钥）。
public final class WorkspaceStore {
    public let path: String
    public let notesDirectory: String
    public let notesStore: NotesFileStore
    public let checkpointStore: TaskCheckpointStore
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.workspace")
    private var state: WorkspaceState

    public static let maxTasks = 200
    public static let maxNotes = 200
    public static let maxFeedback = 100
    public static let maxAudit = 1000
    public static let maxComposerDraftChars = 100_000

    public init(
        path: String? = nil,
        notesDirectory: String? = nil,
        checkpointPath: String? = nil,
        markRunningInterruptedOnLoad: Bool = true
    ) {
        let env = ProcessInfo.processInfo.environment
        let usingDefaultPath = path == nil && (env["SKYDIVE_WORKSPACE"] ?? "").isEmpty
        if usingDefaultPath {
            LegacyDataMigration.migrateIfNeeded()
        }
        var resolved = path
            ?? env["SKYDIVE_WORKSPACE"]
            ?? (AppPaths.homeDirectory + "/.local/share/skydive-re/state.json")
        if usingDefaultPath {
            resolved = LegacyDataMigration.readablePath(
                new: resolved,
                legacy: LegacyDataMigration.legacyDataPath("state.json")
            )
        }
        let stateDir = (resolved as NSString).deletingLastPathComponent
        let envNotes = (env["SKYDIVE_NOTES_DIR"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNotesDir: String
        if let notesDirectory, !notesDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedNotesDir = (notesDirectory as NSString).expandingTildeInPath
        } else if !envNotes.isEmpty {
            resolvedNotesDir = (envNotes as NSString).expandingTildeInPath
        } else {
            resolvedNotesDir = stateDir + "/notes"
        }
        let resolvedCheckpoint = checkpointPath
            ?? env["SKYDIVE_CHECKPOINT"]
            ?? (stateDir + "/checkpoint.json")
        let noteStore = NotesFileStore(directory: resolvedNotesDir)
        let cpStore = TaskCheckpointStore(path: resolvedCheckpoint)
        var loaded = WorkspaceStore.read(from: resolved)
        var changed = WorkspaceStore.reconcileNotes(
            state: &loaded,
            statePath: resolved,
            noteStore: noteStore
        )
        if markRunningInterruptedOnLoad {
            for idx in loaded.tasks.indices where loaded.tasks[idx].status == "running" {
                loaded.tasks[idx].status = "interrupted"
                loaded.tasks[idx].updatedAt = Date()
                cpStore.markInterrupted(forTaskID: loaded.tasks[idx].id)
                changed = true
            }
            if !loaded.tasks.isEmpty {
                cpStore.markRunningInterrupted()
            }
        }
        self.path = resolved
        self.notesDirectory = resolvedNotesDir
        self.notesStore = noteStore
        self.checkpointStore = cpStore
        self.state = loaded
        if changed { persist() }
    }

    public static func read(from path: String) -> WorkspaceState {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return WorkspaceState()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(WorkspaceState.self, from: data) else {
            return WorkspaceState()
        }
        return decoded
    }

    /// 迁移旧 state.json notes 到 notes 目录（先备份 state.json，幂等、不丢数据）；并同步镜像。
    private static func reconcileNotes(
        state: inout WorkspaceState,
        statePath: String,
        noteStore: NotesFileStore
    ) -> Bool {
        var changed = false
        do {
            try noteStore.ensureDirectory()
        } catch {
            // 目录无法创建时不放崩：保留 state 内的 notes 兼容旧行为。
            if state.notesVersion < 1 { state.notesVersion = 1; changed = true }
            return changed
        }
        let diskNotes = noteStore.list()
        let diskIDs = Set(diskNotes.map { $0.id })
        let legacyNotes = state.notes
        let newNotesDir = state.notesVersion < 1 && !legacyNotes.isEmpty
        let missingAll = state.notesVersion >= 1 && diskNotes.isEmpty && !legacyNotes.isEmpty
        if newNotesDir || missingAll {
            backupStateFileIfNeeded(statePath)
        }

        var merged = diskNotes
        for legacy in legacyNotes where !diskIDs.contains(legacy.id) {
            // 已迁移状态下若对应文件存在但损坏，不要用镜像覆盖它。
            if state.notesVersion >= 1,
               let fileName = legacy.fileName,
               FileManager.default.fileExists(atPath: noteStore.directory + "/" + fileName) {
                continue
            }
            if let saved = try? noteStore.save(legacy) {
                merged.append(saved)
                changed = true
            } else if state.notesVersion < 1 {
                // 写文件失败时至少保留内存镜像，避免丢数据。
                merged.append(legacy)
            }
        }
        merged.sort { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return (lhs.fileName ?? "") < (rhs.fileName ?? "")
        }
        if !merged.isEmpty || state.notes.isEmpty || diskNotes.isEmpty {
            if state.notes != merged {
                state.notes = merged
                changed = true
            }
        }
        if state.notesVersion < 1 {
            state.notesVersion = 1
            changed = true
        }
        return changed
    }

    private static func backupStateFileIfNeeded(_ statePath: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: statePath) else { return }
        let backup = statePath + ".pre-notes-backup"
        guard !fm.fileExists(atPath: backup) else { return }
        try? fm.copyItem(atPath: statePath, toPath: backup)
    }

    public var snapshot: WorkspaceState {
        queue.sync { state }
    }

    // MARK: - 任务

    @discardableResult
    public func addTask(_ record: TaskRecord) -> TaskRecord {
        queue.sync {
            state.tasks.insert(record, at: 0)
            if state.tasks.count > WorkspaceStore.maxTasks {
                state.tasks = Array(state.tasks.prefix(WorkspaceStore.maxTasks))
            }
            persist()
            return record
        }
    }

    @discardableResult
    public func updateTask(id: UUID, mutate: (inout TaskRecord) -> Void) -> TaskRecord? {
        queue.sync {
            guard let index = state.tasks.firstIndex(where: { $0.id == id }) else { return nil }
            mutate(&state.tasks[index])
            state.tasks[index].updatedAt = Date()
            let updated = state.tasks[index]
            persist()
            return updated
        }
    }

    public func task(id: UUID) -> TaskRecord? {
        queue.sync { state.tasks.first { $0.id == id } }
    }

    public func deleteTask(id: UUID) {
        queue.sync {
            // 清理关联笔记的 taskID 与任务 checkpoint。
            for idx in state.notes.indices where state.notes[idx].taskID == id {
                state.notes[idx].taskID = nil
                if let saved = try? notesStore.setTaskAssociation(id: state.notes[idx].id, taskID: nil) {
                    state.notes[idx] = saved
                }
            }
            state.tasks.removeAll { $0.id == id }
            checkpointStore.remove(forTaskID: id)
            persist()
        }
    }

    public func clearTasks() {
        queue.sync {
            for idx in state.notes.indices where state.notes[idx].taskID != nil {
                state.notes[idx].taskID = nil
                if let saved = try? notesStore.setTaskAssociation(id: state.notes[idx].id, taskID: nil) {
                    state.notes[idx] = saved
                }
            }
            state.tasks.removeAll()
            checkpointStore.clear()
            persist()
        }
    }

    public func tasks() -> [TaskRecord] {
        queue.sync { state.tasks }
    }

    // MARK: - 笔记文件库

    public func notes() -> [NoteRecord] {
        queue.sync { state.notes }
    }

    /// 从磁盘重新读取 notes 目录并同步 state 镜像（用于外部编辑/损坏恢复）。
    @discardableResult
    public func reloadNotesFromDisk() -> [NoteRecord] {
        queue.sync {
            let disk = notesStore.list()
            // 若目录被删空但 state 镜像有数据，尝试从镜像恢复文件（自愈）。
            if disk.isEmpty && !state.notes.isEmpty {
                var restored: [NoteRecord] = []
                for note in state.notes {
                    if let saved = try? notesStore.save(note) { restored.append(saved) }
                }
                if !restored.isEmpty {
                    state.notes = restored.sorted { $0.updatedAt > $1.updatedAt }
                    persist()
                    return state.notes
                }
            }
            if state.notes != disk {
                state.notes = disk
                persist()
            }
            return state.notes
        }
    }

    @discardableResult
    public func addNote(_ note: NoteRecord = NoteRecord()) -> NoteRecord {
        queue.sync {
            var record = note
            if let saved = try? notesStore.save(record) {
                record = saved
            } else if record.fileName == nil {
                record.fileName = NotesFileStore.sanitizeFileName(record.title)
            }
            state.notes.removeAll { $0.id == record.id }
            state.notes.insert(record, at: 0)
            enforceNoteLimit()
            persist()
            return record
        }
    }

    @discardableResult
    public func createNote(
        title: String,
        body: String = "",
        taskID: UUID? = nil,
        includeInContext: Bool = false
    ) -> NoteRecord? {
        queue.sync {
            let now = Date()
            guard let created = try? notesStore.create(
                title: title,
                body: body,
                createdAt: now,
                updatedAt: now,
                taskID: taskID,
                includeInContext: includeInContext
            ) else {
                // 文件写失败时仍回退到内存镜像，避免用户编辑丢失（下次可重试落盘）。
                var fallback = NoteRecord(title: title.isEmpty ? "新笔记" : title, body: body, updatedAt: now, taskID: taskID, includeInContext: includeInContext)
                fallback.fileName = NotesFileStore.sanitizeFileName(fallback.title)
                state.notes.insert(fallback, at: 0)
                enforceNoteLimit()
                persist()
                return fallback
            }
            state.notes.insert(created, at: 0)
            if let tid = taskID {
                _linkTaskRecord(taskID: tid, noteID: created.id)
            }
            enforceNoteLimit()
            persist()
            return created
        }
    }

    public func note(id: UUID) -> NoteRecord? {
        queue.sync { state.notes.first { $0.id == id } }
    }

    public func findNote(reference: String) -> NoteRecord? {
        let ref = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { return nil }
        return queue.sync {
            if let uuid = UUID(uuidString: ref), let note = state.notes.first(where: { $0.id == uuid }) {
                return note
            }
            if let match = state.notes.first(where: { $0.fileName?.lowercased() == ref.lowercased() || $0.fileName?.lowercased() == (ref.lowercased() + ".md") }) {
                return match
            }
            let lower = ref.lowercased()
            if let match = state.notes.first(where: { $0.title.lowercased() == lower }) {
                return match
            }
            return notesStore.find(reference: ref)
        }
    }

    public func noteFilePath(id: UUID) -> String? {
        queue.sync {
            guard let note = state.notes.first(where: { $0.id == id }), let fileName = note.fileName else { return nil }
            return notesDirectory + "/" + fileName
        }
    }

    @discardableResult
    public func saveNote(id: UUID, title: String, body: String) -> NoteRecord? {
        queue.sync {
            guard let updated = try? notesStore.update(id: id, title: title, body: body) else {
                // 文件层失败时回退内存更新（尽量不丢编辑）。
                guard let index = state.notes.firstIndex(where: { $0.id == id }) else { return nil }
                state.notes[index].title = title
                state.notes[index].body = body
                state.notes[index].updatedAt = Date()
                let note = state.notes[index]
                persist()
                return note
            }
            if let index = state.notes.firstIndex(where: { $0.id == id }) {
                state.notes[index] = updated
            } else {
                state.notes.insert(updated, at: 0)
            }
            persist()
            return updated
        }
    }

    @discardableResult
    public func updateNote(
        id: UUID,
        title: String? = nil,
        body: String? = nil,
        includeInContext: Bool? = nil
    ) -> NoteRecord? {
        queue.sync {
            guard let updated = try? notesStore.update(id: id, title: title, body: body, includeInContext: includeInContext) else {
                return saveNoteLocked(id: id, title: title, body: body, includeInContext: includeInContext)
            }
            if let index = state.notes.firstIndex(where: { $0.id == id }) {
                state.notes[index] = updated
            }
            persist()
            return updated
        }
    }

    private func saveNoteLocked(id: UUID, title: String?, body: String?, includeInContext: Bool?) -> NoteRecord? {
        guard let index = state.notes.firstIndex(where: { $0.id == id }) else { return nil }
        if let title { state.notes[index].title = title }
        if let body { state.notes[index].body = body }
        if let includeInContext { state.notes[index].includeInContext = includeInContext }
        state.notes[index].updatedAt = Date()
        let note = state.notes[index]
        persist()
        return note
    }

    @discardableResult
    public func appendNote(id: UUID, text: String) -> NoteRecord? {
        queue.sync {
            guard let updated = try? notesStore.append(id: id, text: text) else { return nil }
            if let index = state.notes.firstIndex(where: { $0.id == id }) {
                state.notes[index] = updated
            }
            persist()
            return updated
        }
    }

    public func deleteNote(id: UUID) {
        queue.sync {
            let note = state.notes.first { $0.id == id }
            _ = try? notesStore.delete(id: id)
            state.notes.removeAll { $0.id == id }
            for idx in state.tasks.indices {
                state.tasks[idx].noteIDs.removeAll { $0 == id }
            }
            if let taskID = note?.taskID, var cp = checkpointStore.load(forTaskID: taskID) {
                cp.linkedNoteIDs.removeAll { $0 == id }
                cp.updatedAt = Date()
                checkpointStore.save(cp)
            }
            persist()
        }
    }

    // MARK: - 笔记 ↔ 任务关联

    @discardableResult
    public func linkNote(noteID: UUID, taskID: UUID) -> Bool {
        queue.sync {
            guard state.notes.contains(where: { $0.id == noteID }) else { return false }
            if let saved = try? notesStore.setTaskAssociation(id: noteID, taskID: taskID) {
                if let idx = state.notes.firstIndex(where: { $0.id == noteID }) {
                    state.notes[idx] = saved
                }
            } else if let idx = state.notes.firstIndex(where: { $0.id == noteID }) {
                state.notes[idx].taskID = taskID
                state.notes[idx].updatedAt = Date()
            }
            _linkTaskRecord(taskID: taskID, noteID: noteID)
            if var cp = checkpointStore.load(forTaskID: taskID) {
                if !cp.linkedNoteIDs.contains(noteID) {
                    cp.linkedNoteIDs.append(noteID)
                    cp.updatedAt = Date()
                    checkpointStore.save(cp)
                }
            }
            persist()
            return true
        }
    }

    @discardableResult
    public func unlinkNote(noteID: UUID) -> Bool {
        queue.sync {
            guard let note = state.notes.first(where: { $0.id == noteID }) else { return false }
            let oldTask = note.taskID
            if let saved = try? notesStore.setTaskAssociation(id: noteID, taskID: nil) {
                if let idx = state.notes.firstIndex(where: { $0.id == noteID }) {
                    state.notes[idx] = saved
                }
            } else if let idx = state.notes.firstIndex(where: { $0.id == noteID }) {
                state.notes[idx].taskID = nil
                state.notes[idx].updatedAt = Date()
            }
            for idx in state.tasks.indices {
                state.tasks[idx].noteIDs.removeAll { $0 == noteID }
            }
            if let taskID = oldTask, var cp = checkpointStore.load(forTaskID: taskID) {
                cp.linkedNoteIDs.removeAll { $0 == noteID }
                cp.updatedAt = Date()
                checkpointStore.save(cp)
            } else if let oldTask {
                // 任务记录可能已删但 checkpoint 仍在
                if var cp = checkpointStore.load(forTaskID: oldTask) {
                    cp.linkedNoteIDs.removeAll { $0 == noteID }
                    cp.updatedAt = Date()
                    checkpointStore.save(cp)
                }
            }
            persist()
            return true
        }
    }

    public func setNoteIncludeInContext(id: UUID, include: Bool) {
        queue.sync {
            if let saved = try? notesStore.setIncludeInContext(id: id, include: include) {
                if let idx = state.notes.firstIndex(where: { $0.id == id }) {
                    state.notes[idx] = saved
                }
            } else if let idx = state.notes.firstIndex(where: { $0.id == id }) {
                state.notes[idx].includeInContext = include
                state.notes[idx].updatedAt = Date()
            }
            persist()
        }
    }

    public func notes(forTaskID taskID: UUID) -> [NoteRecord] {
        queue.sync {
            let taskNoteIDs = Set(state.tasks.first { $0.id == taskID }?.noteIDs ?? [])
            return state.notes.filter { $0.taskID == taskID || taskNoteIDs.contains($0.id) }
        }
    }

    public func taskNoteIDs(taskID: UUID) -> [UUID] {
        queue.sync { state.tasks.first { $0.id == taskID }?.noteIDs ?? [] }
    }

    private func _linkTaskRecord(taskID: UUID, noteID: UUID) {
        guard let idx = state.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        if !state.tasks[idx].noteIDs.contains(noteID) {
            state.tasks[idx].noteIDs.append(noteID)
            state.tasks[idx].updatedAt = Date()
        }
    }

    /// 当前任务的笔记上下文负载（任务关联 + 全局选中 + 最近笔记，去重并按预算截断）。
    public func notesContextPayload(
        taskID: UUID?,
        maxChars: Int,
        includeRecent: Bool = true
    ) -> NotesContextPayload? {
        guard maxChars > 0 else { return nil }
        return queue.sync {
            let all = state.notes
            var linked: [NoteRecord] = []
            if let taskID {
                let taskNoteIDs = Set(state.tasks.first { $0.id == taskID }?.noteIDs ?? [])
                linked = all.filter { $0.taskID == taskID || taskNoteIDs.contains($0.id) }
            }
            let selected = all.filter { $0.includeInContext }
            let recent = includeRecent ? Array(all.prefix(3)) : []
            return NotesContextBuilder.build(
                taskLinked: linked,
                selected: selected,
                recent: recent,
                maxChars: maxChars
            )
        }
    }

    private func enforceNoteLimit() {
        while state.notes.count > WorkspaceStore.maxNotes {
            let removed = state.notes.removeLast()
            _ = try? notesStore.delete(id: removed.id)
        }
    }

    // MARK: - Composer 草稿

    /// 当前未发送的任务输入草稿（独立于任务/steering；重启后恢复）。
    public func composerDraft() -> String {
        queue.sync { state.composerDraft }
    }

    @discardableResult
    public func saveComposerDraft(_ draft: String) -> String {
        let stored = draft.count > WorkspaceStore.maxComposerDraftChars
            ? String(draft.prefix(WorkspaceStore.maxComposerDraftChars))
            : draft
        queue.sync {
            if state.composerDraft != stored {
                state.composerDraft = stored
                persist()
            }
        }
        return stored
    }

    public func clearComposerDraft() {
        _ = saveComposerDraft("")
    }

    // MARK: - 反馈/审计

    @discardableResult
    public func addFeedback(_ message: String) -> FeedbackRecord {
        let record = FeedbackRecord(message: String(message.prefix(4000)))
        return queue.sync {
            state.feedback.insert(record, at: 0)
            if state.feedback.count > WorkspaceStore.maxFeedback {
                state.feedback = Array(state.feedback.prefix(WorkspaceStore.maxFeedback))
            }
            persist()
            return record
        }
    }

    public func feedback() -> [FeedbackRecord] {
        queue.sync { state.feedback }
    }

    public func appendAudit(kind: String, message: String) {
        let record = AuditRecord(kind: kind, message: String(message.prefix(2000)))
        queue.sync {
            state.audit.append(record)
            if state.audit.count > WorkspaceStore.maxAudit {
                state.audit = Array(state.audit.suffix(WorkspaceStore.maxAudit))
            }
            persist()
        }
    }

    public func audit() -> [AuditRecord] {
        queue.sync { state.audit }
    }

    public func clearAudit() {
        queue.sync {
            state.audit.removeAll()
            persist()
        }
    }

    private func persist() {
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            // 持久化失败不让应用崩溃。
        }
    }
}
