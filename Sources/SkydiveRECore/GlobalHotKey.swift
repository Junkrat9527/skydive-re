import Foundation
import Carbon

/// 全局热键（Carbon RegisterEventHotKey，macOS 14/15 公开 API）。
/// 用于 Option+Space 切换语音输入，不需要辅助功能权限即可注册组合键。
public final class GlobalHotKey {
    public static let defaultKeyCode: UInt32 = UInt32(kVK_Space)
    public static let defaultModifiers: UInt32 = UInt32(optionKey)
    public static let stopKeyCode: UInt32 = UInt32(kVK_ANSI_Period)
    public static let stopModifiers: UInt32 = UInt32(cmdKey | shiftKey)

    private static var nextID: UInt32 = 1
    private static let idLock = NSLock()

    private let keyCode: UInt32
    private let modifiers: UInt32
    private let handler: () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let hotKeyID: EventHotKeyID

    public init?(
        keyCode: UInt32 = GlobalHotKey.defaultKeyCode,
        modifiers: UInt32 = GlobalHotKey.defaultModifiers,
        handler: @escaping () -> Void
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.handler = handler
        GlobalHotKey.idLock.lock()
        let assignedID = GlobalHotKey.nextID
        GlobalHotKey.nextID += 1
        GlobalHotKey.idLock.unlock()
        self.hotKeyID = EventHotKeyID(signature: OSType(0x53504C54), id: assignedID) // "SPLT"
        register()
        if hotKeyRef == nil {
            return nil
        }
    }

    deinit {
        unregister()
    }

    public var isRegistered: Bool {
        hotKeyRef != nil
    }

    private func register() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let instance = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    instance.handler()
                }
                return noErr
            },
            1,
            &eventType,
            selfPointer,
            &handlerRef
        )
        guard installStatus == noErr else { return }
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if registerStatus != noErr {
            if let handlerRef {
                RemoveEventHandler(handlerRef)
                self.handlerRef = nil
            }
            hotKeyRef = nil
        }
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    public func invokeForTesting() {
        handler()
    }
}
