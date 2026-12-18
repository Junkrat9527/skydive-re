import Foundation
import AppKit

public enum ClipboardService {
    @discardableResult
    public static func write(_ text: String) -> Bool {
        let action = {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string)
        }
        if Thread.isMainThread { return action() }
        return DispatchQueue.main.sync(execute: action)
    }

    public static func read() -> String {
        let action = { NSPasteboard.general.string(forType: .string) ?? "" }
        if Thread.isMainThread { return action() }
        return DispatchQueue.main.sync(execute: action)
    }

    @discardableResult
    public static func clear() -> Bool {
        let action = { NSPasteboard.general.clearContents() }
        if Thread.isMainThread {
            action()
        } else {
            DispatchQueue.main.sync(execute: action)
        }
        return true
    }
}
