import AppKit
import LookLeapMac

// LookLeap: look at another display and the cursor is already there.
//
//   LookLeap              run as a menu-bar app
//   LookLeap --version    print the version
//   LookLeap --selftest   check displays, cursor and vision without a camera, print a report
//
// Developer switches, for running the real app on a machine with one display,
// no camera and nobody at the keyboard (they may be combined):
//
//   LookLeap --show-panel            open the control panel right after launch
//   LookLeap --test-layout split     treat the two halves of the main display as two displays
//   LookLeap --replay <folder>       use recorded footage in place of the camera
//   LookLeap --autotest <folder>     run the whole user journey by itself, write pictures and
//                                    a report to the folder, exit 0 (passed), 1 (failed) or
//                                    2 (took too long); needs the two switches above
//   LookLeap --blink-clips <folder>  where the blink footage for the journey's second part is
//                                    (without it: the folder "blink" beside the clips folder)

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print(AppInfo.version)
    exit(0)
}
if arguments.contains("--selftest") {
    exit(SelfTest.run())
}
if let problem = TestMode.activate(LaunchOptions.parse(arguments)) {
    // A developer switch that cannot do what was asked: say so and stop,
    // rather than run as if it had not been given. 64 is the usual exit
    // code for a wrong command line.
    FileHandle.standardError.write(Data("LookLeap: \(problem)\n".utf8))
    exit(64)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// No Dock icon and no main menu: the app lives in the menu bar.
application.setActivationPolicy(.accessory)
application.run()
