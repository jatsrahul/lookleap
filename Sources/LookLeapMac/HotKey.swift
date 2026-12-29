import Carbon.HIToolbox
import Foundation

/// A system-wide keyboard shortcut. LookLeap has three: Control-Option-Command-G
/// switches tracking on and off, Control-Option-Command-M sends the frontmost
/// window to the display the user is facing, Control-Option-Command-S starts
/// and stops scrolling with the eyes. Carbon hot keys need no
/// permission and see no other keystrokes.
public final class HotKey {
    /// The shortcuts LookLeap knows. Each has its own number, by which the
    /// system says which one was pressed.
    public enum Shortcut {
        case toggle
        case sendWindow
        case scroll

        var identifier: UInt32 {
            switch self {
            case .toggle: return 1
            case .sendWindow: return 2
            case .scroll: return 3
            }
        }

        var keyCode: UInt32 {
            switch self {
            case .toggle: return UInt32(kVK_ANSI_G)
            case .sendWindow: return UInt32(kVK_ANSI_M)
            case .scroll: return UInt32(kVK_ANSI_S)
            }
        }

        public var displayName: String {
            switch self {
            case .toggle: return "⌃⌥⌘G"
            case .sendWindow: return "⌃⌥⌘M"
            case .scroll: return "⌃⌥⌘S"
            }
        }
    }

    public static let displayName = Shortcut.toggle.displayName
    public static let sendWindowDisplayName = Shortcut.sendWindow.displayName
    public static let scrollDisplayName = Shortcut.scroll.displayName

    private let shortcut: Shortcut
    private var hotKeyRef: EventHotKeyRef?

    // One handler serves every shortcut: the system hands all of this app's
    // hot-key presses to the same place, and the handler looks up whose it is.
    private static var handlerRef: EventHandlerRef?
    private static var actions: [UInt32: () -> Void] = [:]

    public init(_ shortcut: Shortcut = .toggle) {
        self.shortcut = shortcut
    }

    /// Returns false when another app already owns the shortcut.
    @discardableResult
    public func register(_ action: @escaping () -> Void) -> Bool {
        unregister()
        guard HotKey.installHandler() else { return false }
        HotKey.actions[shortcut.identifier] = action
        // 'LKLP'
        let identifier = EventHotKeyID(signature: OSType(0x4C4B_4C50), id: shortcut.identifier)
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let status = RegisterEventHotKey(
            shortcut.keyCode, modifiers, identifier, GetApplicationEventTarget(), 0, &hotKeyRef
        )
        if status != noErr {
            unregister()
            return false
        }
        return true
    }

    public func unregister() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        hotKeyRef = nil
        HotKey.actions[shortcut.identifier] = nil
        // The handler is only kept while a shortcut needs it.
        if HotKey.actions.isEmpty { HotKey.removeHandler() }
    }

    deinit { unregister() }

    /// Installs the one handler for hot-key presses, unless it is in place.
    private static func installHandler() -> Bool {
        if handlerRef != nil { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
        )
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                // Which of the shortcuts was pressed is all that is read from
                // the event.
                var pressed = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed
                )
                guard status == noErr else { return status }
                let identifier = pressed.id
                DispatchQueue.main.async { HotKey.actions[identifier]?() }
                return noErr
            },
            1, &eventType, nil, &handlerRef
        )
        if installed != noErr {
            handlerRef = nil
            return false
        }
        return true
    }

    private static func removeHandler() {
        if let ref = handlerRef { RemoveEventHandler(ref) }
        handlerRef = nil
    }
}
