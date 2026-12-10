import AppKit
import LookLeapMac

// LookLeap: look at another display and the cursor is already there.
//
//   LookLeap              run as a menu-bar app
//   LookLeap --version    print the version
//   LookLeap --selftest   check displays, cursor and vision without a camera, print a report

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print(AppInfo.version)
    exit(0)
}
if arguments.contains("--selftest") {
    exit(SelfTest.run())
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// No Dock icon and no main menu: the app lives in the menu bar.
application.setActivationPolicy(.accessory)
application.run()
