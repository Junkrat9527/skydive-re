import Foundation
import Carbon
import AppKit

/// 可自定义全局快捷键组合（Carbon keyCode + 修饰键）与改键录制器。
public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & KeyCombo.relevantMask
    }

    public static let relevantMask: UInt32 = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    public static let defaultLauncher = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    public static let defaultStop = KeyCombo(keyCode: UInt32(kVK_ANSI_Period), modifiers: UInt32(cmdKey | shiftKey))

    public var isFunctionKeyWithoutModifiers: Bool {
        let fnKeys: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4), UInt32(kVK_F5), UInt32(kVK_F6),
            UInt32(kVK_F7), UInt32(kVK_F8), UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12)
        ]
        return fnKeys.contains(keyCode)
    }

    /// 至少一个修饰键，或功能键；避免录制到普通字母导致误触。
    public var isUsable: Bool {
        modifiers != 0 && !keyCodeIsModifierOnly || isFunctionKeyWithoutModifiers
    }

    public var keyCodeIsModifierOnly: Bool {
        let mods: Set<UInt32> = [
            UInt32(kVK_Command), UInt32(kVK_Shift), UInt32(kVK_Option), UInt32(kVK_Control),
            UInt32(kVK_RightCommand), UInt32(kVK_RightShift), UInt32(kVK_RightOption), UInt32(kVK_RightControl),
            UInt32(kVK_CapsLock), UInt32(kVK_Function)
        ]
        return mods.contains(keyCode)
    }

    public var keyName: String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Comma: return ","
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Forward Delete"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key\(keyCode)"
        }
    }

    public var displayString: String {
        var out = ""
        if modifiers & UInt32(controlKey) != 0 { out += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { out += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { out += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { out += "⌘" }
        return out + keyName
    }

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.init(keyCode: keyCode, modifiers: carbonModifiers)
    }

    public init?(event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers, !chars.isEmpty || event.keyCode != 0 else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    /// 检测与另一组合的冲突；相同 keyCode+modifiers 冲突。
    public func conflicts(with other: KeyCombo) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    /// 返回中文冲突提示；nil 表示无冲突。
    public static func conflictMessage(keyCode: UInt32, carbonModifiers: UInt32, against: [(String, KeyCombo)]) -> String? {
        let candidate = KeyCombo(keyCode: keyCode, modifiers: carbonModifiers)
        for (name, combo) in against where candidate.conflicts(with: combo) {
            return "快捷键 \(candidate.displayString) 已被「\(name)」占用，请换一个组合。"
        }
        return nil
    }
}

/// Carbon 修饰键辅助：供 SwiftUI/NSEvent 录制与全局注册共用。
public enum KeyComboFormatter {
    public static func display(keyCode: UInt32, modifiers: UInt32) -> String {
        KeyCombo(keyCode: keyCode, modifiers: modifiers).displayString
    }
}
