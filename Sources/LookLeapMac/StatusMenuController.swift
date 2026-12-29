import AppKit
import LookLeapCore
import SwiftUI

/// The eye in the menu bar and the control panel that opens under it.
///
/// The panel is a SwiftUI view (`PanelView`) inside a popover. The controller
/// owns the one view model: `refresh()` reads the present state off the
/// coordinator into it, and the views draw it. The coordinator calls
/// `refresh()` whenever anything changes, so an open panel follows live.
final class StatusMenuController: NSObject, NSPopoverDelegate {
    private unowned let app: AppCoordinator
    private let item: NSStatusItem
    private let model = PanelModel()
    private let popover = NSPopover()
    private var hosting: NSHostingController<PanelView>?
    /// When the panel last closed, to tell "the click that closed it" from
    /// "a click to open it".
    private var closedAt: TimeInterval = -Double.infinity
    /// Only for the automated run's picture of the whole panel.
    private var wholePanelWindow: NSWindow?

    init(app: AppCoordinator) {
        self.app = app
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        // Transient: a click anywhere else, or Esc, closes the panel.
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        if let button = item.button {
            button.target = self
            button.action = #selector(eyeClicked(_:))
        }
        refresh()
    }

    /// Updates the icon and, while the panel is open, what the panel shows.
    /// Cheap; called whenever the state changes.
    func refresh() {
        refreshIcon()
        if popover.isShown { fillModel() }
    }

    private func refreshIcon() {
        guard let button = item.button else { return }
        let image = NSImage(systemSymbolName: symbolName(for: app.mood), accessibilityDescription: AppInfo.name)
            ?? NSImage(systemSymbolName: "eye", accessibilityDescription: AppInfo.name)
        if let image = image {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "LL"
        }
        button.toolTip = "\(AppInfo.name): \(app.statusLine)"
    }

    private func symbolName(for mood: AppCoordinator.Mood) -> String {
        switch mood {
        case .following: return "eye"
        case .resting: return "eye.slash"
        case .attention: return "eye.trianglebadge.exclamationmark"
        }
    }

    // MARK: Opening and closing

    var isPanelShown: Bool { popover.isShown }

    /// The panel's own view, for the automated run's pictures.
    var panelView: NSView? { popover.isShown ? hosting?.view : nil }

    @objc private func eyeClicked(_ sender: Any?) {
        if popover.isShown {
            closePanel()
        } else if AppInfo.now - closedAt > 0.3 {
            // A click on the eye while the panel is open first closes it as
            // "a click outside"; that same click must not open it again.
            showPanel()
        }
    }

    func showPanel() {
        guard !popover.isShown, let button = item.button else { return }
        // The model first: the views must be measured with what they will show.
        fillModel()
        let controller: NSHostingController<PanelView>
        if let existing = hosting {
            controller = existing
        } else {
            controller = NSHostingController(rootView: PanelView(model: model, app: app))
            // Measured once by hand, so that the panel opens at its right size…
            let wanted = controller.view.fittingSize
            // …and from then on the popover follows the SwiftUI content by
            // itself, also when "More options" opens or closes.
            controller.sizingOptions = [.preferredContentSize]
            hosting = controller
            popover.contentViewController = controller
            if wanted.width >= 100, wanted.height >= 100 {
                popover.contentSize = wanted
            }
        }
        // A menu-bar app is not the active app when its icon is clicked. It
        // has to become active for the panel to take the keyboard (Esc) and
        // to notice clicks elsewhere.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    func closePanel() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidClose(_ notification: Notification) {
        closedAt = AppInfo.now
    }

    // MARK: The whole panel, for the automated run

    /// Shows the panel once more at its full height, in a plain window in the
    /// top-left corner of the screen, and returns its view. On a small screen
    /// the real panel scrolls, so a picture of it cannot show every card;
    /// this one can, even where it is taller than the screen.
    func showWholePanel() -> NSView? {
        closeWholePanel()
        var state = currentState()
        state.maxBodyHeight = 10_000
        let tall = PanelModel()
        tall.state = state
        let controller = NSHostingController(rootView: PanelView(model: tall, app: app))
        let size = controller.view.fittingSize
        guard size.width >= 100, size.height >= 100 else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? size.height
        let frame = NSRect(x: 0, y: top - size.height, width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        wholePanelWindow = window
        return controller.view
    }

    func closeWholePanel() {
        wholePanelWindow?.orderOut(nil)
        wholePanelWindow = nil
    }

    /// Shows the header and the cards the eye features changed in a plain
    /// window of their own, like `showWholePanel`, and returns the view.
    /// `closeWholePanel` closes it again.
    func showEyesCards() -> NSView? {
        closeWholePanel()
        let tall = PanelModel()
        tall.state = currentState()
        let controller = NSHostingController(rootView: PanelEyesCards(model: tall, app: app))
        let size = controller.view.fittingSize
        guard size.width >= 100, size.height >= 100 else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? size.height
        let frame = NSRect(x: 0, y: top - size.height, width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        wholePanelWindow = window
        return controller.view
    }

    // MARK: The model

    private func fillModel() {
        let fresh = currentState()
        if fresh != model.state { model.state = fresh }
    }

    /// What the panel should show right now, read off the coordinator.
    private func currentState() -> PanelState {
        let settings = app.settings
        var state = PanelState()

        let mood = app.mood
        state.mood = mood
        let symbol = symbolName(for: mood)
        // Older systems lack the eye with the warning badge.
        state.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil ? symbol : "eye"
        state.statusLine = app.statusLine
        state.enabled = settings.enabled

        if let profile = app.currentProfile {
            state.calibrated = true
            state.calibrationText = PanelText.calibration(profile.quality)
            state.calibrationLevel = PanelText.level(of: profile.quality.grade)
        }

        let devices = CameraManager.devices()
        let active = app.resolvedCameraID
        state.cameraChoice = settings.cameraID ?? ""
        var cameras: [PanelCamera] = []
        for device in devices {
            let inUse = settings.cameraID == nil && active == device.id
            cameras.append(PanelCamera(id: device.id, title: device.name + (inUse ? "  (in use)" : "")))
        }
        if let chosen = settings.cameraID, !devices.contains(where: { $0.id == chosen }) {
            // The drop-down needs an entry for what is selected.
            cameras.append(PanelCamera(id: chosen, title: "Chosen camera (not connected)"))
        }
        state.cameras = cameras

        state.responsiveness = settings.responsiveness
        state.speedCaption = PanelText.speedCaption(settings.responsiveness)
        state.sensitivity = settings.sensitivity

        state.landing = settings.jumpTarget
        state.landingCaption = PanelText.landingCaption(settings.jumpTarget)
        state.showRing = settings.showJumpHighlight
        state.ignoreLookingAway = settings.ignoreLookingAway
        state.focusWindow = settings.focusWindowAfterJump
        state.pauseOnBattery = settings.pauseOnBattery
        state.startAtLogin = LoginItem.isEnabled
        state.hotkey = settings.hotkeyEnabled
        state.learnFromMouse = settings.learnFromMouse
        state.checkForUpdates = settings.checkForUpdates

        let windowControlAllowed = PermissionCenter.accessibilityGranted
        state.warpOnTouch = settings.warpOnTouch
        state.followInside = settings.followInside
        state.allEyesOn = settings.allEyeFeaturesOn
        state.scrollCaption = PanelText.blinkScrollCaption(
            shortcut: HotKey.scrollDisplayName, taken: settings.blinkScroll && !app.scrollShortcutRegistered
        )
        state.blinkScroll = settings.blinkScroll
        state.sendWindow = settings.sendWindowHotkey
        state.sendWindowCaption = PanelText.sendWindowCaption(
            shortcut: HotKey.sendWindowDisplayName,
            taken: settings.sendWindowHotkey && !app.sendWindowRegistered
        )
        state.needsFinerCalibration = PanelText.asksForFinerCalibration(
            settings: settings, profile: app.currentProfile
        )
        state.needsWindowControl = PanelText.asksForWindowControl(
            settings: settings, allowed: windowControlAllowed
        )

        state.cameraPermission = app.cameraPermission
        if windowControlAllowed {
            state.windowControl = .allowed
        } else if settings.needsWindowControl {
            // An option that controls other apps' windows is on.
            state.windowControl = .needed
        } else {
            state.windowControl = .notNeeded
        }

        let stats = app.jumpStats
        state.statsLine = PanelText.stats(jumps: stats.jumps, undone: stats.undone)
        state.versionLine = "\(AppInfo.name) \(AppInfo.version)"
        switch app.updater.state {
        case .idle:
            state.updateLine = ""
        case .checking:
            state.updateLine = "Checking for updates…"
            state.updateBusy = true
        case .upToDate:
            state.updateLine = "Up to date"
        case .available(let release):
            state.updateLine = "Version \(release.version) is available"
            state.update = release
        case .installing(let progress):
            state.updateLine = progress
            state.updateBusy = true
        case .failed(let why):
            state.updateLine = why
        }

        // Keep the whole panel on the screen it hangs from: what is left
        // under the menu bar, less the header, the footer and a margin.
        let screen = item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let available = Double(screen?.visibleFrame.height ?? 800)
        let fixed = Double(PanelMetrics.headerHeight + PanelMetrics.footerAllowance)
        state.maxBodyHeight = max(220, (available - fixed - 28).rounded())
        return state
    }
}
