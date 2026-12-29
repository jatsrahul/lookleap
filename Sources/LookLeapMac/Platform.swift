import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import LookLeapCore
import IOKit.ps
import ServiceManagement

/// Fixed facts about this app.
public enum AppInfo {
    public static let name = "LookLeap"
    public static let bundleID = "com.jatsrahul.lookleap"
    /// Where releases are published and where the update check looks.
    public static let updates = UpdateSource(
        owner: "jatsrahul", repository: "lookleap", assetPrefix: "LookLeap", otherNames: ["lookleap-mac"]
    )

    /// The version in Info.plist, or 0.0.0 when run outside an app bundle (tests, `swift run`).
    public static var version: SemanticVersion {
        let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return text.flatMap { SemanticVersion($0) } ?? SemanticVersion(major: 0, minor: 0, patch: 0)
    }

    /// ~/Library/Application Support/LookLeap/state.json
    public static var stateFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(name).appendingPathComponent("state.json")
    }

    /// Monotonic seconds; the clock for frames, dwell times and cooldowns.
    public static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

// MARK: - Displays

/// Reads the display arrangement in the coordinate space the cursor uses:
/// global display coordinates, origin at the top-left corner of the primary
/// display, y growing downward.
public enum ScreenProvider {
    public static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
        return CGDirectDisplayID(number.uint32Value)
    }

    /// A key that stays the same for a physical display across restarts and ports.
    public static func stableID(for displayID: CGDirectDisplayID) -> String {
        if let unmanaged = CGDisplayCreateUUIDFromDisplayID(displayID) {
            let uuid = unmanaged.takeRetainedValue()
            if let text = CFUUIDCreateString(nil, uuid) { return text as String }
        }
        return "display-\(displayID)"
    }

    public static func currentLayout() -> ScreenLayout {
        // Developer switch `--test-layout split`: the two halves of the main
        // display stand in for two displays.
        if TestMode.options.splitLayout {
            let bounds = CGDisplayBounds(CGMainDisplayID())
            if bounds.width >= 2, bounds.height >= 1 {
                return TestLayout.halves(of: ScreenRect(
                    x: Double(bounds.origin.x), y: Double(bounds.origin.y),
                    width: Double(bounds.width), height: Double(bounds.height)
                ))
            }
        }
        var screens: [ScreenInfo] = []
        for screen in NSScreen.screens {
            guard let id = displayID(of: screen) else { continue }
            let bounds = CGDisplayBounds(id)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            screens.append(ScreenInfo(
                id: stableID(for: id),
                name: screen.localizedName,
                frame: ScreenRect(
                    x: Double(bounds.origin.x), y: Double(bounds.origin.y),
                    width: Double(bounds.width), height: Double(bounds.height)
                ),
                isMain: CGDisplayIsMain(id) != 0
            ))
        }
        return ScreenLayout(screens: screens)
    }

    public static func nsScreen(withID id: String) -> NSScreen? {
        // Both halves of a split test layout live on the main display, which
        // AppKit lists first.
        if TestLayout.isTestScreen(id) { return NSScreen.screens.first }
        return NSScreen.screens.first { screen in
            displayID(of: screen).map { stableID(for: $0) } == id
        }
    }

    /// Where a window that covers `screen` goes, in AppKit's coordinates.
    /// For a real display that is the display's own frame; for one half of a
    /// split test layout it is that half of the main display.
    public static func appKitFrame(of screen: ScreenInfo) -> NSRect? {
        if TestLayout.isTestScreen(screen.id) {
            let primaryHeight = Double(CGDisplayBounds(CGMainDisplayID()).height)
            return NSRect(
                x: screen.frame.x, y: primaryHeight - screen.frame.y - screen.frame.height,
                width: screen.frame.width, height: screen.frame.height
            )
        }
        return nsScreen(withID: screen.id)?.frame
    }

    /// AppKit measures from the bottom-left corner of the primary display.
    public static func appKitPoint(fromGlobal p: ScreenPoint) -> NSPoint {
        let primaryHeight = Double(CGDisplayBounds(CGMainDisplayID()).height)
        return NSPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// The part of `screen` that windows may use: the display without the
    /// menu bar and the Dock, in global display coordinates. For one half of
    /// a split test layout it is that half's share of it.
    public static func visibleFrame(of screen: ScreenInfo) -> ScreenRect? {
        guard let visible = nsScreen(withID: screen.id)?.visibleFrame else { return nil }
        let primaryHeight = Double(CGDisplayBounds(CGMainDisplayID()).height)
        let usable = ScreenRect(
            x: Double(visible.origin.x),
            y: primaryHeight - Double(visible.origin.y) - Double(visible.height),
            width: Double(visible.width), height: Double(visible.height)
        )
        return WindowPlacement.overlap(usable, screen.frame)
    }
}

// MARK: - Cursor

public enum CursorController {
    /// The cursor position in global display coordinates.
    public static func location() -> ScreenPoint {
        if let event = CGEvent(source: nil) {
            let l = event.location
            return ScreenPoint(x: Double(l.x), y: Double(l.y))
        }
        let l = NSEvent.mouseLocation
        let primaryHeight = Double(CGDisplayBounds(CGMainDisplayID()).height)
        return ScreenPoint(x: Double(l.x), y: primaryHeight - Double(l.y))
    }

    /// Moves the cursor. No permission is needed for this call.
    @discardableResult
    public static func warp(to p: ScreenPoint) -> Bool {
        let result = CGWarpMouseCursorPosition(CGPoint(x: p.x, y: p.y))
        // After a warp the system ignores the mouse for about a quarter of a
        // second unless the two are re-associated.
        CGAssociateMouseAndMouseCursorPosition(1)
        return result == .success
    }

    /// The system's counters of how long ago the hands last did something.
    /// They are kept by the system and need no permission; no key or click
    /// content is ever read.
    ///
    /// Every counter is read from the state of the whole session, which also
    /// counts events that apps post. `withHardwareScroll` reads the scroll
    /// counter a second time from the devices alone: LookLeap's own scroll
    /// events are in the first reading and not in the second, which is how
    /// `OwnInput` tells them from a hand on the wheel.
    static func counters(withHardwareScroll: Bool) -> HandCounters {
        let state = CGEventSourceStateID.combinedSessionState
        func since(_ type: CGEventType) -> Double {
            CGEventSource.secondsSinceLastEventType(state, eventType: type)
        }
        let pointer = min(since(.mouseMoved), since(.leftMouseDragged), since(.rightMouseDragged),
                          since(.otherMouseDragged))
        let down = CGEventSource.buttonState(state, button: .left)
            || CGEventSource.buttonState(state, button: .right)
            || CGEventSource.buttonState(state, button: .center)
        var hardware: Double?
        if withHardwareScroll {
            hardware = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .scrollWheel)
        }
        return HandCounters(
            pointer: pointer, scroll: since(.scrollWheel), hardwareScroll: hardware,
            key: since(.keyDown), buttonDown: down
        )
    }

    /// What the user's hands are doing, as the system counts it: any input,
    /// whoever made it. The app's own jumps and scrolling are taken out by
    /// `AssistActions.handActivity`, which knows when they happened.
    public static func activity() -> HandActivity {
        OwnInput.activity(
            counters(withHardwareScroll: false), sinceOwnWarp: .infinity, sinceOwnScroll: .infinity
        )
    }

    /// Seconds since any keyboard or mouse input at all.
    public static func secondsSinceAnyInput() -> Double {
        let a = activity()
        let state = CGEventSourceStateID.combinedSessionState
        let click = min(
            CGEventSource.secondsSinceLastEventType(state, eventType: .leftMouseDown),
            CGEventSource.secondsSinceLastEventType(state, eventType: .rightMouseDown)
        )
        return min(a.secondsSinceMouseMove, a.secondsSinceKey, click)
    }
}

// MARK: - Permissions

public enum PermissionState: String {
    case granted, denied, notAsked, restricted
}

public enum PermissionCenter {
    /// Addresses of the System Settings page for one privacy list, most
    /// specific first. macOS has renamed these pages more than once, so the
    /// list ends with the Privacy & Security page itself.
    public static func settingsURLs(anchor: String) -> [String] {
        [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        ]
    }

    public static let cameraSettingsURLs = settingsURLs(anchor: "Privacy_Camera")
    /// The permission that lets one app control another's windows. macOS 26
    /// and earlier call it Accessibility; macOS 27 lists it as "Device Control
    /// and Data Access" and, from 27.3, "System & App Protection Override".
    public static let windowControlSettingsURLs = settingsURLs(anchor: "Privacy_Accessibility")

    public static var camera: PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notAsked
        @unknown default: return .denied
        }
    }

    /// Shows the system's camera prompt (only the first time).
    public static func requestCamera(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// Control of other apps' windows is needed for "also bring the window
    /// to the front", for "scroll with a double blink" (scroll events may
    /// only be posted with it) and for "send window". Nothing else uses it.
    public static var accessibilityGranted: Bool { AXIsProcessTrusted() }

    /// Adds the app to the system's list for this permission and shows the
    /// system's prompt where the system still shows one.
    public static func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Opens the first of `urls` that the system accepts.
    public static func openSettings(_ urls: [String]) {
        for text in urls {
            if let target = URL(string: text), NSWorkspace.shared.open(target) { return }
        }
    }

    /// Clears this app's entry for one privacy service so that macOS asks
    /// again. `service` is "Camera" or "Accessibility".
    @discardableResult
    public static func reset(service: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, AppInfo.bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - Power and session

public enum PowerMonitor {
    public static var onBattery: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue()
        else { return false }
        return (source as String) == "Battery Power"
    }

    public static var lowPowerMode: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
}

/// Tracks whether the user's session is in front and awake.
public final class SessionMonitor {
    public private(set) var isActive = true
    public var onChange: (() -> Void)?
    private var tokens: [NSObjectProtocol] = []
    private var locked = false
    private var asleep = false
    private var resigned = false

    public init() {}

    public func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ apply: @escaping (SessionMonitor) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                apply(self)
                self.refresh()
            })
        }
        watch(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true }
        watch(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false }
        watch(workspace, NSWorkspace.willSleepNotification) { $0.asleep = true }
        watch(workspace, NSWorkspace.didWakeNotification) { $0.asleep = false }
        watch(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.resigned = true }
        watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.resigned = false }
        watch(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        watch(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
    }

    private func refresh() {
        let active = !(locked || asleep || resigned)
        if active != isActive {
            isActive = active
            onChange?()
        }
    }
}

// MARK: - Start at login

public enum LoginItem {
    public static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    public static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

// MARK: - Window focus (optional, needs Accessibility)

public enum WindowFocus {
    /// Brings the window under `p` to the front and makes its app active.
    /// Does nothing without the Accessibility permission. No click is sent.
    public static func focusWindow(at p: ScreenPoint) {
        guard AXIsProcessTrusted() else { return }
        let system = AXUIElementCreateSystemWide()
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success,
              let hit = found
        else { return }

        var window: AXUIElement?
        var current = hit
        for _ in 0..<16 {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &role)
            if let text = role as? String, text == (kAXWindowRole as String) {
                window = current
                break
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let next = parent, CFGetTypeID(next) == AXUIElementGetTypeID()
            else { break }
            current = unsafeBitCast(next, to: AXUIElement.self)
        }

        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier
        else { return }
        if let window = window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        // Since macOS 14 the system ignores a background app that asks for
        // another app to be activated. The permission to control windows
        // reaches further: with it the app itself can be told to come forward.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
}
