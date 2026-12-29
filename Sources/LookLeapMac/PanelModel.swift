import AppKit
import LookLeapCore
import SwiftUI

/// One camera in the panel's drop-down.
struct PanelCamera: Equatable, Identifiable {
    let id: String
    let title: String
}

/// Whether LookLeap may control other apps' windows, as the panel shows it.
enum PanelWindowControl: Equatable {
    case allowed
    /// Not allowed, and not needed: every option that uses it is off.
    case notNeeded
    /// Not allowed although an option that needs it is on.
    case needed
}

/// Everything the control panel shows, as plain values. The controller reads
/// it off the coordinator each time something changes; the views only draw
/// it. Being `Equatable`, an unchanged state is not published again, so the
/// once-a-second housekeeping does not redraw an open panel for nothing.
struct PanelState: Equatable {
    // Header
    var mood: AppCoordinator.Mood = .resting
    var symbol = "eye.slash"
    var statusLine = ""
    var enabled = false

    // Calibration
    var calibrated = false
    var calibrationText = PanelText.notCalibrated
    var calibrationLevel: PanelLevel = .bad

    // Camera. An empty choice stands for "System Default".
    var cameraChoice = ""
    var cameras: [PanelCamera] = []

    // Speed and edge
    var responsiveness: Responsiveness = .fast
    var speedCaption = ""
    var sensitivity: Sensitivity = .normal

    // Options
    var landing: JumpTarget = .lastPosition
    var landingCaption = PanelText.landingCaption(.lastPosition)
    var showRing = true
    var ignoreLookingAway = true
    var focusWindow = false
    var pauseOnBattery = false
    var startAtLogin = false
    var hotkey = true
    var learnFromMouse = true
    var checkForUpdates = true

    // Eyes (beta)
    var warpOnTouch = false
    var followInside = false
    var allEyesOn = false
    var scrollCaption = PanelText.blinkScrollCaption(shortcut: HotKey.scrollDisplayName, taken: false)
    var blinkScroll = false
    var sendWindow = false
    var sendWindowCaption = PanelText.sendWindowCaption(shortcut: HotKey.sendWindowDisplayName, taken: false)
    /// A switch is on that needs nine dots per display, and the calibration has fewer.
    var needsFinerCalibration = false
    /// Scrolling or sending windows is on and the permission for it is missing.
    var needsWindowControl = false

    // Permissions
    var cameraPermission: PermissionState = .notAsked
    var windowControl: PanelWindowControl = .notNeeded

    // Footer
    var statsLine = PanelText.noJumps
    var versionLine = ""
    var updateLine = ""
    var update: ReleaseInfo?
    var updateBusy = false

    /// The most room the scrolling middle part may take, so that the panel
    /// never grows taller than the screen it hangs from.
    var maxBodyHeight: Double = 600
}

/// The one view model of the control panel. `StatusMenuController.refresh()`
/// fills it; the views observe it.
final class PanelModel: ObservableObject {
    @Published var state = PanelState()
}
