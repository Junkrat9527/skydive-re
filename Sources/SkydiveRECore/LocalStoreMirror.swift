import Foundation

/// 把权威源 `WorkspaceStore` 的任务/笔记变更镜像到 SQLite `tasks`/`note_files` 两张表。
/// 只订阅变更并串行写入，不负责历史、不启动迁移；写失败记审计并保留权威源。
public final class LocalStoreMirror {
    public let workspace: WorkspaceStore
    public let store: SQLiteLocalStore
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.local-store-mirror")

    public init(workspace: WorkspaceStore, store: SQLiteLocalStore) {
        self.workspace = workspace
        self.store = store
        workspace.onMutation = { [weak self] mutation in
            self?.enqueue(mutation)
        }
    }

    private func enqueue(_ mutation: WorkspaceMutation) {
        queue.async { [weak self] in
            self?.apply(mutation)
        }
    }

    private func apply(_ mutation: WorkspaceMutation) {
        do {
            switch mutation {
            case .taskUpsert(let task):
                try store.upsertTask(task)
            case .taskDelete(let id):
                try store.deleteTaskRow(id: id)
            case .tasksClear:
                try store.clearTaskRows()
            case .noteUpsert(let note):
                try store.upsertNote(note)
            case .noteDelete(let id):
                try store.deleteNoteRow(id: id)
            case .notesReload(let notes):
                try store.replaceNoteRows(notes)
            }
        } catch {
            recordFailure(mutationDescription(mutation), error)
        }
    }

    private func mutationDescription(_ mutation: WorkspaceMutation) -> String {
        switch mutation {
        case .taskUpsert(let task): return "taskUpsert \(task.id.uuidString)"
        case .taskDelete(let id): return "taskDelete \(id.uuidString)"
        case .tasksClear: return "tasksClear"
        case .noteUpsert(let note): return "noteUpsert \(note.id.uuidString)"
        case .noteDelete(let id): return "noteDelete \(id.uuidString)"
        case .notesReload(let notes): return "notesReload \(notes.count)"
        }
    }

    private func recordFailure(_ operation: String, _ error: Error) {
        _ = store.saveAudit(
            kind: "mirror",
            message: "SQLite 镜像写入失败（保留权威源 workspace）：\(operation) error=\(error.localizedDescription)"
        )
    }

    /// 等待已入队的镜像变更全部应用完（自测与启动同步使用）。
    public func flush() {
        queue.sync {}
    }

    /// 用 workspace 快照在单事务内覆盖 tasks/note_files 两表镜像（启动时调用一次）。
    @discardableResult
    public func syncAll() -> Bool {
        queue.sync {
            let snapshot = workspace.snapshot
            do {
                try store.syncMirror(tasks: snapshot.tasks, notes: snapshot.notes)
                return true
            } catch {
                recordFailure("syncAll", error)
                return false
            }
        }
    }
}
