import Carbon.HIToolbox
import Foundation

/// A system-wide keyboard shortcut (Control-Option-Command-G) that switches
/// tracking on and off. Carbon hot keys need no permission and see no other
/// keystrokes.
public final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private static var action: (() -> Void)?

    public static let displayName = "⌃⌥⌘G"

    public init() {}

    /// Returns false when another app already owns the shortcut.
    @discardableResult
    public func register(_ action: @escaping () -> Void) -> Bool {
        unregister()
        HotKey.action = action
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
        )
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                DispatchQueue.main.async { HotKey.action?() }
                return noErr
            },
            1, &eventType, nil, &handlerRef
        )
        guard installed == noErr else { return false }
        // 'LKLP'
        let identifier = EventHotKeyID(signature: OSType(0x4C4B_4C50), id: 1)
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_G), modifiers, identifier, GetApplicationEventTarget(), 0, &hotKeyRef
        )
        if status != noErr {
            unregister()
            return false
        }
        return true
    }

    public func unregister() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let ref = handlerRef { RemoveEventHandler(ref) }
        hotKeyRef = nil
        handlerRef = nil
    }

    deinit { unregister() }
}
