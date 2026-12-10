import AppKit
import LookLeapCore

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(
        _ title: String, checked: Bool = false, enabled: Bool = true, key: String = "",
        handler: (() -> Void)? = nil
    ) {
        self.init(title: title, action: nil, keyEquivalent: key)
        self.handler = handler
        if handler != nil {
            target = self
            action = #selector(fire)
        }
        state = checked ? .on : .off
        isEnabled = enabled && handler != nil
    }

    @objc private func fire() {
        handler?()
    }
}

/// The eye in the menu bar and everything under it. The menu is rebuilt each
/// time it opens, so it always shows the present state.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private unowned let app: AppCoordinator
    private let item: NSStatusItem
    private let menu = NSMenu()

    init(app: AppCoordinator) {
        self.app = app
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refresh()
    }

    /// Updates the icon. Cheap; called whenever the state changes.
    func refresh() {
        guard let button = item.button else { return }
        let symbol: String
        switch app.mood {
        case .following: symbol = "eye"
        case .resting: symbol = "eye.slash"
        case .attention: symbol = "eye.trianglebadge.exclamationmark"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppInfo.name)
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        build(menu)
    }

    private func submenu(_ title: String, _ fill: (NSMenu) -> Void) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        fill(child)
        parent.submenu = child
        return parent
    }

    private func build(_ menu: NSMenu) {
        let settings = app.settings

        menu.addItem(ActionItem(app.statusLine))
        if let profile = app.currentProfile {
            let percent = Int((profile.quality.accuracy * 100).rounded())
            menu.addItem(ActionItem("Calibration: \(profile.quality.grade.rawValue), \(percent)%"))
        }
        menu.addItem(.separator())

        let shortcut = settings.hotkeyEnabled && app.hotKeyRegistered ? "   \(HotKey.displayName)" : ""
        menu.addItem(ActionItem(settings.enabled ? "Turn Off\(shortcut)" : "Turn On\(shortcut)") { [unowned app] in
            app.toggle()
        })
        menu.addItem(ActionItem(app.currentProfile == nil ? "Calibrate…" : "Recalibrate…") { [unowned app] in
            app.startCalibration()
        })
        menu.addItem(.separator())

        // Camera
        menu.addItem(submenu("Camera") { sub in
            let devices = CameraManager.devices()
            let active = app.resolvedCameraID
            sub.addItem(ActionItem("System Default", checked: settings.cameraID == nil) { [unowned app] in
                app.updateSettings { $0.cameraID = nil }
            })
            sub.addItem(.separator())
            if devices.isEmpty {
                sub.addItem(ActionItem("No camera found"))
            }
            for device in devices {
                let chosen = settings.cameraID == device.id
                let inUse = settings.cameraID == nil && active == device.id
                sub.addItem(ActionItem(device.name + (inUse ? "  (in use)" : ""), checked: chosen) { [unowned app] in
                    app.updateSettings { $0.cameraID = device.id }
                })
            }
            sub.addItem(.separator())
            sub.addItem(ActionItem("Live Preview…") { [unowned app] in app.showPreview() })
        })

        // Speed
        menu.addItem(submenu("Speed") { sub in
            for choice in Responsiveness.allCases {
                sub.addItem(ActionItem(choice.title, checked: settings.responsiveness == choice) { [unowned app] in
                    app.updateSettings { $0.responsiveness = choice }
                })
            }
            sub.addItem(.separator())
            sub.addItem(ActionItem("How long a look must last before the cursor follows."))
        })

        // Sensitivity
        menu.addItem(submenu("Near the Screen Edge") { sub in
            for choice in Sensitivity.allCases {
                sub.addItem(ActionItem(choice.title, checked: settings.sensitivity == choice) { [unowned app] in
                    app.updateSettings { $0.sensitivity = choice }
                })
            }
            sub.addItem(.separator())
            sub.addItem(ActionItem("Eager jumps sooner at the border between screens."))
        })

        // Options
        menu.addItem(submenu("Options") { sub in
            sub.addItem(ActionItem("Return to Where the Cursor Was", checked: settings.jumpTarget == .lastPosition) { [unowned app] in
                app.updateSettings { $0.jumpTarget = .lastPosition }
            })
            sub.addItem(ActionItem("Always Land in the Middle", checked: settings.jumpTarget == .center) { [unowned app] in
                app.updateSettings { $0.jumpTarget = .center }
            })
            sub.addItem(.separator())
            sub.addItem(ActionItem("Show a Ring Where the Cursor Lands", checked: settings.showJumpHighlight) { [unowned app] in
                app.updateSettings { $0.showJumpHighlight.toggle() }
            })
            sub.addItem(ActionItem("Ignore Looks Away From the Screens", checked: settings.ignoreLookingAway) { [unowned app] in
                app.updateSettings { $0.ignoreLookingAway.toggle() }
            })
            sub.addItem(ActionItem("Also Bring That Window to the Front", checked: settings.focusWindowAfterJump) { [unowned app] in
                let turningOn = !app.settings.focusWindowAfterJump
                app.updateSettings { $0.focusWindowAfterJump = turningOn }
                if turningOn, !PermissionCenter.accessibilityGranted { app.fixAccessibility() }
            })
            sub.addItem(.separator())
            sub.addItem(ActionItem("Keep the Camera Off on Battery", checked: settings.pauseOnBattery) { [unowned app] in
                app.updateSettings { $0.pauseOnBattery.toggle() }
            })
            sub.addItem(ActionItem("Shortcut \(HotKey.displayName) Turns It On and Off", checked: settings.hotkeyEnabled) { [unowned app] in
                app.updateSettings { $0.hotkeyEnabled.toggle() }
            })
            sub.addItem(ActionItem("Start at Login", checked: LoginItem.isEnabled) {
                do {
                    try LoginItem.set(!LoginItem.isEnabled)
                } catch {
                    NSApp.activate(ignoringOtherApps: true)
                    let box = NSAlert()
                    box.messageText = "Start at Login could not be changed"
                    box.informativeText = "Move LookLeap to your Applications folder and try again.\n\n\(error.localizedDescription)"
                    box.runModal()
                }
            })
            sub.addItem(ActionItem("Check for Updates Automatically", checked: settings.checkForUpdates) { [unowned app] in
                app.updateSettings { $0.checkForUpdates.toggle() }
            })
        })

        // Permissions
        menu.addItem(submenu("Permissions") { sub in
            switch PermissionCenter.camera {
            case .granted:
                sub.addItem(ActionItem("Camera: allowed", checked: true))
            case .notAsked:
                sub.addItem(ActionItem("Camera: not asked yet. Ask Now…") { [unowned app] in app.askForCamera() })
            case .denied, .restricted:
                sub.addItem(ActionItem("Camera: not allowed. Open Settings…") {
                    PermissionCenter.openSettings(PermissionCenter.cameraSettingsURLs)
                })
            }
            // "Window control" is LookLeap's own word for it: macOS calls this
            // permission Accessibility up to macOS 26 and something else in 27.
            if PermissionCenter.accessibilityGranted {
                sub.addItem(ActionItem("Window control: allowed", checked: true))
            } else {
                let needed = settings.focusWindowAfterJump
                sub.addItem(ActionItem(
                    needed ? "Window control: not allowed. Open Settings…"
                        : "Window control: not needed (only for bringing windows to the front)"
                ) { [unowned app] in app.fixAccessibility() })
            }
            sub.addItem(.separator())
            sub.addItem(ActionItem("Reset and Ask Again…") { [unowned app] in app.resetPermissions() })
        })

        menu.addItem(.separator())

        // Updates
        switch app.updater.state {
        case .available(let release):
            menu.addItem(ActionItem("Update to \(release.version)…") { [unowned app] in app.confirmAndInstall(release) })
        case .checking:
            menu.addItem(ActionItem("Checking for Updates…"))
        case .installing(let progress):
            menu.addItem(ActionItem(progress))
        case .upToDate:
            menu.addItem(ActionItem("Check for Updates…") { [unowned app] in app.updater.check() })
            menu.addItem(ActionItem("LookLeap \(AppInfo.version) is the newest version."))
        case .failed(let why):
            menu.addItem(ActionItem("Check for Updates…") { [unowned app] in app.updater.check() })
            menu.addItem(ActionItem(why))
        case .idle:
            menu.addItem(ActionItem("Check for Updates…") { [unowned app] in app.updater.check() })
        }
        menu.addItem(ActionItem("About LookLeap \(AppInfo.version)") {
            if let url = URL(string: "https://github.com/\(AppInfo.updates.owner)/\(AppInfo.updates.repository)") {
                NSWorkspace.shared.open(url)
            }
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit LookLeap", key: "q") { NSApp.terminate(nil) })
    }
}
