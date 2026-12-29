import AppKit
import LookLeapCore
import SwiftUI

// The control panel that opens under the eye in the menu bar: a coloured
// header that shows the state at a glance, cards for calibration, camera,
// speed, edge behaviour, options, the eye features and permissions, and a
// footer with the running totals, the version and the update and quit buttons.
//
// The views draw `PanelModel.state` and nothing else. Every control acts at
// once by calling the coordinator; the coordinator then refreshes the model,
// so what is shown always follows what is true. No settings logic lives here.
//
// The layout, wording and colours are those of the shared Mac and Windows
// design. Each view body is kept small so the compiler checks it quickly.

enum PanelMetrics {
    static let width: CGFloat = 340
    static let headerHeight: CGFloat = 92
    /// Room kept for the footer when working out how tall the middle may be:
    /// the totals, up to three lines of update message, and the buttons.
    static let footerAllowance: CGFloat = 124
}

enum PanelPalette {
    static func rgb(_ hex: Int) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    /// The accent of prominent buttons and switches.
    static let teal = rgb(0x0E7490)
    static let green = rgb(0x16A34A)
    static let amber = rgb(0xD97706)
    static let red = rgb(0xDC2626)

    /// The header's diagonal gradient, top-left to bottom-right.
    static func header(_ mood: AppCoordinator.Mood) -> [Color] {
        switch mood {
        case .following: return [rgb(0x0E7490), rgb(0x312E81)]
        case .resting: return [rgb(0x475569), rgb(0x1E293B)]
        case .attention: return [rgb(0xD97706), rgb(0x9A3412)]
        }
    }

    static func dot(_ level: PanelLevel) -> Color {
        switch level {
        case .good: return green
        case .fair: return amber
        case .bad: return red
        case .idle: return Color.gray
        }
    }
}

extension View {
    /// The look every card shares: 12 inside, corner 10, a subtle fill.
    func panelCard() -> some View {
        self
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
    }
}

// MARK: - Small pieces

struct PanelDot: View {
    let level: PanelLevel

    var body: some View {
        Circle()
            .fill(PanelPalette.dot(level))
            .frame(width: 9, height: 9)
    }
}

struct PanelCardTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(Color.secondary)
    }
}

struct PanelCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A setting with its name on the left and its switch on the right.
struct PanelSwitchRow: View {
    let title: String
    let isOn: Binding<Bool>

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

// MARK: - Header

struct PanelHeader: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var enabled: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.enabled },
            set: { on in self.app.setEnabled(on) }
        )
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PanelEyeTile(symbol: model.state.symbol)
            PanelHeaderText(status: model.state.statusLine)
            Spacer(minLength: 8)
            Toggle("", isOn: enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.large)
        }
        .padding(16)
        .frame(width: PanelMetrics.width, height: PanelMetrics.headerHeight)
        .background(
            LinearGradient(
                colors: PanelPalette.header(model.state.mood),
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
    }
}

/// The eye on its rounded tile: open while following, crossed out while
/// resting or off, with a warning badge when something needs attention.
struct PanelEyeTile: View {
    let symbol: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.18))
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(Color.white)
        }
        .frame(width: 40, height: 40)
    }
}

struct PanelHeaderText: View {
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("LookLeap")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.white)
            Text(status)
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Cards

struct PanelCalibrationCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            PanelDot(level: model.state.calibrationLevel)
            Text(model.state.calibrationText)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if model.state.calibrated {
                Button("Recalibrate…") { self.app.startCalibration() }
            } else {
                Button("Calibrate…") { self.app.startCalibration() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .panelCard()
    }
}

struct PanelCameraCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var choice: Binding<String> {
        Binding<String>(
            get: { self.model.state.cameraChoice },
            set: { id in
                self.app.updateSettings { $0.cameraID = id.isEmpty ? nil : id }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                PanelCardTitle(text: "Camera")
                Spacer(minLength: 8)
                Button("Live Preview") { self.app.showPreview() }
                    .controlSize(.small)
            }
            // A row of its own: camera names can be long.
            Picker("Camera", selection: choice) {
                Text("System Default").tag("")
                ForEach(model.state.cameras) { camera in
                    Text(camera.title).tag(camera.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .panelCard()
    }
}

struct PanelSpeedCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var speed: Binding<Responsiveness> {
        Binding<Responsiveness>(
            get: { self.model.state.responsiveness },
            set: { value in
                self.app.updateSettings { $0.responsiveness = value }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelCardTitle(text: "Speed")
            Picker("Speed", selection: speed) {
                Text("Instant").tag(Responsiveness.instant)
                Text("Fast").tag(Responsiveness.fast)
                Text("Balanced").tag(Responsiveness.balanced)
                Text("Relaxed").tag(Responsiveness.relaxed)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            PanelCaption(text: model.state.speedCaption)
        }
        .panelCard()
    }
}

struct PanelEdgeCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var edge: Binding<Sensitivity> {
        Binding<Sensitivity>(
            get: { self.model.state.sensitivity },
            set: { value in
                self.app.updateSettings { $0.sensitivity = value }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelCardTitle(text: "Near the screen edge")
            Picker("Near the screen edge", selection: edge) {
                Text("Eager").tag(Sensitivity.eager)
                Text("Normal").tag(Sensitivity.normal)
                Text("Careful").tag(Sensitivity.careful)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            PanelCaption(text: PanelText.edgeCaption)
        }
        .panelCard()
    }
}

struct PanelOptionsCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    /// A switch that shows one fact of the panel's state and, when flipped,
    /// changes one setting through the coordinator.
    private func setting(
        _ read: @escaping (PanelState) -> Bool,
        _ write: @escaping (inout LookLeapSettings, Bool) -> Void
    ) -> Binding<Bool> {
        Binding<Bool>(
            get: { read(self.model.state) },
            set: { on in
                self.app.updateSettings { write(&$0, on) }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelLandingControl(model: model, app: app)
            PanelSwitchRow(
                title: "Show a ring where the cursor lands",
                isOn: setting({ $0.showRing }, { $0.showJumpHighlight = $1 })
            )
            PanelSwitchRow(
                title: "Ignore looks away from the screens",
                isOn: setting({ $0.ignoreLookingAway }, { $0.ignoreLookingAway = $1 })
            )
            DisclosureGroup("More options") {
                PanelMoreOptions(model: model, app: app)
            }
            .font(.system(size: 13))
        }
        .panelCard()
    }
}

/// Where the cursor lands on the display it jumps to: one of three choices,
/// with a line under them that says what the chosen one does.
struct PanelLandingControl: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var landing: Binding<JumpTarget> {
        Binding<JumpTarget>(
            get: { self.model.state.landing },
            set: { value in self.app.setLanding(value) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PanelText.landingLabel)
                .font(.system(size: 13))
            Picker(PanelText.landingLabel, selection: landing) {
                Text(PanelText.title(of: .lastPosition)).tag(JumpTarget.lastPosition)
                Text(PanelText.title(of: .center)).tag(JumpTarget.center)
                Text(PanelText.title(of: .gaze)).tag(JumpTarget.gaze)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            PanelCaption(text: model.state.landingCaption)
        }
    }
}

/// The options behind the "More options" disclosure.
struct PanelMoreOptions: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private func setting(
        _ read: @escaping (PanelState) -> Bool,
        _ write: @escaping (inout LookLeapSettings, Bool) -> Void
    ) -> Binding<Bool> {
        Binding<Bool>(
            get: { read(self.model.state) },
            set: { on in
                self.app.updateSettings { write(&$0, on) }
            }
        )
    }

    private var startAtLogin: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.startAtLogin },
            set: { on in self.app.setStartAtLogin(on) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelSwitchRow(
                title: "Keep the camera off on battery",
                isOn: setting({ $0.pauseOnBattery }, { $0.pauseOnBattery = $1 })
            )
            PanelSwitchRow(title: "Start at login", isOn: startAtLogin)
            PanelSwitchRow(
                title: "Shortcut \(HotKey.displayName) turns it on and off",
                isOn: setting({ $0.hotkey }, { $0.hotkeyEnabled = $1 })
            )
            PanelSwitchRow(
                title: "Learn from how I use the mouse",
                isOn: setting({ $0.learnFromMouse }, { $0.learnFromMouse = $1 })
            )
            PanelSwitchRow(
                title: "Check for updates automatically",
                isOn: setting({ $0.checkForUpdates }, { $0.checkForUpdates = $1 })
            )
        }
        .padding(.top, 8)
    }
}

// MARK: - Eyes (beta)

/// A switch of the Eyes card with the line under it that says what it does.
struct PanelEyesRow: View {
    let title: String
    let caption: String
    let isOn: Binding<Bool>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PanelSwitchRow(title: title, isOn: isOn)
            PanelCaption(text: caption)
        }
    }
}

/// A line in amber: something a switched-on feature still needs.
struct PanelAmberLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(PanelPalette.amber)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Needs a finer calibration" with the button that starts one.
struct PanelFinerCalibrationLine: View {
    let app: AppCoordinator

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            PanelAmberLine(text: PanelText.needsFinerCalibration)
            Spacer(minLength: 8)
            Button(PanelText.calibrateButton) { self.app.startCalibration() }
                .controlSize(.small)
                .fixedSize()
        }
    }
}

/// The features that go by where the eyes look and by blinks. Every one is
/// a switch and is off until the user turns it on.
struct PanelEyesCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    private var warpOnTouch: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.warpOnTouch },
            set: { on in self.app.setWarpOnTouch(on) }
        )
    }

    /// Scrolling and sending windows need a permission, which the
    /// coordinator asks for when one of them is switched on.
    private var blinkScroll: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.blinkScroll },
            set: { on in self.app.setBlinkScroll(on) }
        )
    }

    private var followInside: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.followInside },
            set: { on in self.app.setFollowInside(on) }
        )
    }

    private var focusWindow: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.focusWindow },
            set: { on in self.app.setFocusWindowAfterJump(on) }
        )
    }

    private var sendWindow: Binding<Bool> {
        Binding<Bool>(
            get: { self.model.state.sendWindow },
            set: { on in self.app.setSendWindow(on) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                PanelCardTitle(text: PanelText.eyesTitle)
                Spacer(minLength: 8)
                if !model.state.allEyesOn {
                    Button(PanelText.allOnButton) { self.app.turnOnAllEyeFeatures() }
                        .controlSize(.small)
                        .fixedSize()
                }
            }
            if model.state.needsFinerCalibration {
                PanelFinerCalibrationLine(app: app)
            }
            PanelEyesRow(
                title: PanelText.followInsideTitle, caption: PanelText.followInsideCaption, isOn: followInside
            )
            PanelEyesRow(
                title: PanelText.warpOnTouchTitle, caption: PanelText.warpOnTouchCaption, isOn: warpOnTouch
            )
            PanelEyesRow(
                title: PanelText.blinkScrollTitle, caption: model.state.scrollCaption, isOn: blinkScroll
            )
            PanelEyesRow(
                title: PanelText.sendWindowTitle, caption: model.state.sendWindowCaption, isOn: sendWindow
            )
            PanelEyesRow(
                title: PanelText.focusWindowTitle, caption: PanelText.focusWindowCaption, isOn: focusWindow
            )
            if model.state.needsWindowControl {
                PanelAmberLine(text: PanelText.needsWindowControl)
            }
        }
        .panelCard()
    }
}

// MARK: - Permissions

struct PanelPermissionsCard: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelCardTitle(text: "Permissions")
            PanelCameraPermissionRow(permission: model.state.cameraPermission, app: app)
            PanelWindowControlRow(control: model.state.windowControl, app: app)
            Button("Reset and ask again…") { self.app.resetPermissions() }
                .buttonStyle(.link)
                .font(.system(size: 11))
        }
        .panelCard()
    }
}

struct PanelCameraPermissionRow: View {
    let permission: PermissionState
    let app: AppCoordinator

    private var level: PanelLevel {
        switch permission {
        case .granted: return .good
        case .notAsked: return .fair
        case .denied, .restricted: return .bad
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            PanelDot(level: level)
            Text("Camera")
                .font(.system(size: 13))
            Spacer(minLength: 8)
            if permission == .granted {
                PanelCaption(text: "Allowed")
            } else if permission == .notAsked {
                Button("Ask Now") { self.app.askForCamera() }
                    .controlSize(.small)
            } else {
                Button("Open Settings") { self.app.openCameraSettings() }
                    .controlSize(.small)
            }
        }
    }
}

/// "Window control" is LookLeap's own word for the permission that lets it
/// bring another app's window to the front, move it to another display and
/// scroll it: macOS calls it Accessibility up to macOS 26 and something else
/// in 27.
struct PanelWindowControlRow: View {
    let control: PanelWindowControl
    let app: AppCoordinator

    private var level: PanelLevel {
        switch control {
        case .allowed: return .good
        case .notNeeded: return .idle
        case .needed: return .fair
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            PanelDot(level: level)
            Text("Window control")
                .font(.system(size: 13))
            Spacer(minLength: 8)
            if control == .allowed {
                PanelCaption(text: "Allowed")
            } else if control == .notNeeded {
                PanelCaption(text: "Not needed")
            } else {
                Button("Open Settings") { self.app.fixAccessibility() }
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - Body and footer

struct PanelBody: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelCalibrationCard(model: model, app: app)
            PanelCameraCard(model: model, app: app)
            PanelSpeedCard(model: model, app: app)
            PanelEdgeCard(model: model, app: app)
            PanelOptionsCard(model: model, app: app)
            PanelEyesCard(model: model, app: app)
            PanelPermissionsCard(model: model, app: app)
        }
        .padding(14)
    }
}

struct PanelFooter: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelCaption(text: model.state.statsLine)
            // How the update check stands, on lines of its own across the
            // whole panel. Beside the buttons a long message used to squeeze
            // them until their names were cut short.
            if !model.state.updateLine.isEmpty {
                PanelUpdateMessage(text: model.state.updateLine)
            }
            HStack(alignment: .center, spacing: 8) {
                PanelCaption(text: model.state.versionLine)
                Spacer(minLength: 8)
                // The buttons are always as wide as their names.
                PanelUpdateButton(model: model, app: app)
                    .fixedSize()
                Button("Quit") { self.app.quit() }
                    .fixedSize()
            }
        }
        .padding(14)
    }
}

/// How the update check stands: "Up to date", or why it failed.
struct PanelUpdateMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(Color.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(text)
    }
}

/// "Update to x.y.z" (prominent) when a newer version exists, otherwise
/// "Check for Updates".
struct PanelUpdateButton: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        if let release = model.state.update {
            Button("Update to " + release.version.description) { self.app.confirmAndInstall(release) }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Check for Updates") { self.app.updater.check() }
                .disabled(model.state.updateBusy)
        }
    }
}

// MARK: - The whole panel

struct PanelView: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(model: model, app: app)
            // On a small screen the cards scroll between the header and the
            // footer; on a large one the panel is simply as tall as its cards.
            ScrollView(.vertical, showsIndicators: true) {
                PanelBody(model: model, app: app)
            }
            .frame(maxHeight: CGFloat(model.state.maxBodyHeight))
            Divider()
            PanelFooter(model: model, app: app)
        }
        .frame(width: PanelMetrics.width)
        .background(Color(nsColor: NSColor.windowBackgroundColor))
        .tint(PanelPalette.teal)
    }
}

/// Only for the automated run's picture: the header and the cards the eye
/// features changed (where the cursor lands, the Eyes card, the permissions),
/// drawn by the panel's own views from the panel's own state. In the real
/// panel these cards sit below the fold on a small screen, where a picture
/// of the panel cannot show them.
struct PanelEyesCards: View {
    @ObservedObject var model: PanelModel
    let app: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(model: model, app: app)
            VStack(alignment: .leading, spacing: 10) {
                PanelOptionsCard(model: model, app: app)
                PanelEyesCard(model: model, app: app)
                PanelPermissionsCard(model: model, app: app)
            }
            .padding(14)
        }
        .frame(width: PanelMetrics.width)
        .background(Color(nsColor: NSColor.windowBackgroundColor))
        .tint(PanelPalette.teal)
    }
}
