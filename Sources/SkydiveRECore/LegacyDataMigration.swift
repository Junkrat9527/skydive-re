import Foundation

/// 本机路径解析：优先使用 HOME 环境变量（便于隔离测试与自定义环境），缺失时回退系统用户目录。
public enum AppPaths {
    public static var homeDirectory: String {
        if let home = ProcessInfo.processInfo.environment["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !home.isEmpty {
            return home
        }
        return NSHomeDirectory()
    }
}

/// 旧目录名兼容：仅用于从旧版本首次启动时复制配置与数据到新目录，绝不删除旧数据、绝不覆盖已存在的新文件。
public enum LegacyDataMigration {
    public static let legacyDirectoryName = "screenpilot"
    public static let currentDirectoryName = "skydive-re"

    public static func legacyConfigPath(_ file: String, home: String = AppPaths.homeDirectory) -> String {
        home + "/.config/" + legacyDirectoryName + "/" + file
    }

    public static func currentConfigPath(_ file: String, home: String = AppPaths.homeDirectory) -> String {
        home + "/.config/" + currentDirectoryName + "/" + file
    }

    public static func legacyDataPath(_ relative: String, home: String = AppPaths.homeDirectory) -> String {
        home + "/.local/share/" + legacyDirectoryName + "/" + relative
    }

    public static func currentDataPath(_ relative: String, home: String = AppPaths.homeDirectory) -> String {
        home + "/.local/share/" + currentDirectoryName + "/" + relative
    }

    /// 启动时调用：把旧配置目录中的 settings.json / config.json 与旧数据目录中的内容复制到新目录。
    /// 只复制缺失项，不覆盖新目录已有文件，不删除旧目录。
    public static func migrateIfNeeded(home: String = AppPaths.homeDirectory, fileManager: FileManager = .default) {
        for file in ["settings.json", "config.json"] {
            let old = legacyConfigPath(file, home: home)
            let new = currentConfigPath(file, home: home)
            migrateFileIfNeeded(from: old, to: new, fileManager: fileManager)
        }
        let oldData = home + "/.local/share/" + legacyDirectoryName
        let newData = home + "/.local/share/" + currentDirectoryName
        migrateDirectoryIfNeeded(from: oldData, to: newData, fileManager: fileManager)
    }

    /// 迁移单文件；目标已存在时保持不变；源不存在时什么都不做。
    @discardableResult
    public static func migrateFileIfNeeded(from oldPath: String, to newPath: String, fileManager: FileManager = .default) -> Bool {
        guard fileManager.fileExists(atPath: oldPath),
              !fileManager.fileExists(atPath: newPath) else {
            return false
        }
        do {
            let parent = (newPath as NSString).deletingLastPathComponent
            try fileManager.createDirectory(atPath: parent, withIntermediateDirectories: true)
            try fileManager.copyItem(atPath: oldPath, toPath: newPath)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: newPath)
            return true
        } catch {
            return false
        }
    }

    /// 迁移目录（递归合并缺失项）；目标已存在时只补充缺失条目；源不存在时什么都不做。
    @discardableResult
    public static func migrateDirectoryIfNeeded(from oldDir: String, to newDir: String, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: oldDir, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        if !fileManager.fileExists(atPath: newDir) {
            do {
                let parent = (newDir as NSString).deletingLastPathComponent
                try fileManager.createDirectory(atPath: parent, withIntermediateDirectories: true)
                try fileManager.copyItem(atPath: oldDir, toPath: newDir)
                return true
            } catch {
                return false
            }
        }
        var destIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: newDir, isDirectory: &destIsDir), destIsDir.boolValue,
              let entries = try? fileManager.contentsOfDirectory(atPath: oldDir) else {
            return false
        }
        var changed = false
        for entry in entries {
            let src = oldDir + "/" + entry
            let dst = newDir + "/" + entry
            var srcIsDir: ObjCBool = false
            fileManager.fileExists(atPath: src, isDirectory: &srcIsDir)
            if fileManager.fileExists(atPath: dst) {
                var dstIsDir: ObjCBool = false
                fileManager.fileExists(atPath: dst, isDirectory: &dstIsDir)
                if srcIsDir.boolValue && dstIsDir.boolValue {
                    changed = migrateDirectoryIfNeeded(from: src, to: dst, fileManager: fileManager) || changed
                }
            } else {
                do {
                    try fileManager.copyItem(atPath: src, toPath: dst)
                    changed = true
                } catch {
                    // 忽略单个条目的复制失败，继续处理其余条目。
                }
            }
        }
        return changed
    }

    /// 读取路径回退：优先新路径，其次旧路径，都不存在时返回新路径。
    public static func readablePath(new: String, legacy: String, fileManager: FileManager = .default) -> String {
        if fileManager.fileExists(atPath: new) { return new }
        if fileManager.fileExists(atPath: legacy) { return legacy }
        return new
    }
}
