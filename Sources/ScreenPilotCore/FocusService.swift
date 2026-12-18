import Foundation
import AppKit
import ApplicationServices

/// 无障碍/公开 API 的焦点与窗口导航动作（尽力而为；不绕过 TCC，不操作受保护的登录/密码界面）。
public enum FocusService {
    public static let supportedTargets: Set<String> = [
        "application", "window", "floating_window", "menu_bar", "dock",
        "next_control", "next_window", "toolbar", "status_items"
    ]

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    public static func perform(target rawTarget: String, appHint: String? = nil) -> (ok: Bool, detail: String) {
        let target = normalize(rawTarget)
        guard supportedTargets.contains(target) else {
            return (false, "未知焦点目标: \(rawTarget)")
        }
        if target == "application" {
            guard let app = findApplication(hint: appHint) else {
                return (false, "未找到应用: \(appHint ?? "frontmost")")
            }
            let ok = app.activate(options: [.activateIgnoringOtherApps])
            return (ok, ok ? "activate \(app.localizedName ?? app.bundleIdentifier ?? "app")" : "激活应用失败")
        }
        let running = NSWorkspace.shared.frontmostApplication ?? activeApplication()
        guard let running else { return (false, "没有前台应用") }
        let appElement = AXUIElementCreateApplication(running.processIdentifier)

        switch target {
        case "window", "floating_window":
            guard let window = copyElement(appElement, attribute: kAXFocusedWindowAttribute)
                ?? copyElement(appElement, attribute: kAXMainWindowAttribute) else {
                return (false, "当前应用没有可聚焦窗口")
            }
            let err = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            return (err == .success, err == .success ? "已抬起窗口" : "AX raise 失败(\(err.rawValue))")
        case "next_window":
            guard let windows = copyArray(appElement, attribute: kAXWindowsAttribute), !windows.isEmpty else {
                return (false, "当前应用没有窗口列表")
            }
            let focused = copyElement(appElement, attribute: kAXFocusedWindowAttribute)
            let idx = windows.firstIndex(where: { win in focused.map { CFEqual($0, win) } ?? false }) ?? -1
            let next = windows[(idx + 1) % windows.count]
            let err = AXUIElementPerformAction(next, kAXRaiseAction as CFString)
            return (err == .success, err == .success ? "切换到下一个窗口" : "AX 切换窗口失败(\(err.rawValue))")
        case "menu_bar":
            guard let menuBar = copyElement(appElement, attribute: kAXMenuBarAttribute) else {
                return (false, "当前应用没有菜单栏")
            }
            let err = AXUIElementPerformAction(menuBar, kAXPressAction as CFString)
            if err == .success { return (true, "已打开菜单栏") }
            if let children = copyArray(menuBar, attribute: kAXChildrenAttribute), let first = children.first {
                let childErr = AXUIElementPerformAction(first, kAXPressAction as CFString)
                return (childErr == .success, childErr == .success ? "已打开菜单栏" : "菜单栏 AX 操作失败(\(childErr.rawValue))")
            }
            return (false, "菜单栏 AX 操作失败(\(err.rawValue))")
        case "dock":
            let dockApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            if let dock = dockApps.first {
                let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
                if let children = copyArray(dockElement, attribute: kAXChildrenAttribute), let list = children.first {
                    let err = AXUIElementPerformAction(list, kAXRaiseAction as CFString)
                    if err == .success { return (true, "已聚焦 Dock") }
                }
                let ok = dock.activate(options: [.activateIgnoringOtherApps])
                return (ok, ok ? "已激活 Dock" : "Dock 焦点请求失败")
            }
            return (false, "未找到 Dock 进程")
        case "next_control":
            // 由 InputExecutor 发送 Tab；这里仅确认目标已识别。
            return (true, "next_control(由执行器发送 Tab)")
        case "toolbar":
            guard let window = copyElement(appElement, attribute: kAXFocusedWindowAttribute),
                  let children = copyArray(window, attribute: kAXChildrenAttribute) else {
                return (false, "当前窗口没有可读取的工具栏")
            }
            if let toolbar = children.first(where: { (copyString($0, attribute: kAXRoleAttribute) ?? "") == "AXToolbar" }) {
                let err = AXUIElementPerformAction(toolbar, kAXRaiseAction as CFString)
                return (err == .success, err == .success ? "已聚焦工具栏" : "工具栏 AX 操作失败(\(err.rawValue))")
            }
            return (false, "当前窗口未找到 AXToolbar")
        case "status_items":
            if let extras = elementByRunningProcessName("SystemUIServer") {
                if let bar = copyElement(extras, attribute: "AXExtrasMenuBar"),
                   let items = copyArray(bar, attribute: kAXChildrenAttribute), let first = items.first {
                    let err = AXUIElementPerformAction(first, kAXPressAction as CFString)
                    return (err == .success, err == .success ? "已打开状态栏项目" : "状态栏 AX 操作失败(\(err.rawValue))")
                }
            }
            return (false, "无法读取状态栏项目（可能需要辅助功能权限）")
        default:
            return (false, "未知焦点目标: \(target)")
        }
    }

    private static func activeApplication() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first(where: { $0.isActive })
    }

    private static func findApplication(hint: String?) -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications
        guard let hint, !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return NSWorkspace.shared.frontmostApplication
        }
        let needle = hint.lowercased()
        if let exact = apps.first(where: { ($0.bundleIdentifier ?? "").lowercased() == needle }) {
            return exact
        }
        if let name = apps.first(where: { ($0.localizedName ?? "").lowercased() == needle }) {
            return name
        }
        return apps.first(where: {
            ($0.localizedName ?? "").lowercased().contains(needle)
                || ($0.bundleIdentifier ?? "").lowercased().contains(needle)
        })
    }

    private static func elementByRunningProcessName(_ name: String) -> AXUIElement? {
        for app in NSWorkspace.shared.runningApplications {
            if (app.executableURL?.lastPathComponent == name) || (app.localizedName == name) {
                return AXUIElementCreateApplication(app.processIdentifier)
            }
        }
        return nil
    }

    private static func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func copyArray(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return nil }
        return array
    }

    private static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
