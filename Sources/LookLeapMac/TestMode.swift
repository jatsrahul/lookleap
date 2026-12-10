import Foundation
import LookLeapCore

/// The developer switches on the command line. A build machine has one
/// display, no camera and nobody sitting at it; with these switches the real
/// app can still be run from end to end there. They change where input comes
/// from (which displays, which pictures), never the logic under test.
///
///   --test-layout split   report the two halves of the main display as two displays
///   --replay <folder>     recorded footage in place of the camera
///   --autotest <folder>   drive the whole user journey, write pictures and a report, exit
///   --blink-clips <folder> where the blink footage for the journey's second part is
///                          (without it: the folder "blink" beside the clips folder)
///   --show-panel          open the control panel right after launch
public struct LaunchOptions: Equatable {
    public var splitLayout = false
    public var replayFolder: String?
    public var autotestFolder: String?
    public var blinkFolder: String?
    public var showPanel = false
    /// What is wrong with the command line, in words; empty when it is fine.
    public var problems: [String] = []

    public init() {}

    /// True when any developer switch was given.
    public var isActive: Bool {
        splitLayout || replayFolder != nil || autotestFolder != nil || blinkFolder != nil || showPanel
    }

    /// The folder with the blink footage: the one named on the command
    /// line, or "blink" beside the clips folder. Nil without `--replay`.
    public var resolvedBlinkFolder: String? {
        if let folder = blinkFolder { return folder }
        guard let clips = replayFolder else { return nil }
        return URL(fileURLWithPath: clips).deletingLastPathComponent().appendingPathComponent("blink").path
    }

    /// Reads the switches from a full argument list (the first entry is the
    /// program itself). Arguments it does not know are left alone: macOS adds
    /// some of its own.
    public static func parse(_ arguments: [String]) -> LaunchOptions {
        var options = LaunchOptions()
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            let next: String? = index + 1 < arguments.count ? arguments[index + 1] : nil
            switch argument {
            case "--test-layout":
                if next == "split" {
                    options.splitLayout = true
                    index += 1
                } else {
                    options.problems.append("--test-layout must be followed by the word split")
                }
            case "--replay":
                if let folder = next, !folder.hasPrefix("--") {
                    options.replayFolder = folder
                    index += 1
                } else {
                    options.problems.append("--replay must be followed by the folder that holds the clips")
                }
            case "--autotest":
                if let folder = next, !folder.hasPrefix("--") {
                    options.autotestFolder = folder
                    index += 1
                } else {
                    options.problems.append("--autotest must be followed by the folder for its results")
                }
            case "--blink-clips":
                if let folder = next, !folder.hasPrefix("--") {
                    options.blinkFolder = folder
                    index += 1
                } else {
                    options.problems.append("--blink-clips must be followed by the folder that holds the blink footage")
                }
            case "--show-panel":
                options.showPanel = true
            default:
                break
            }
            index += 1
        }
        if options.autotestFolder != nil, !options.splitLayout || options.replayFolder == nil {
            options.problems.append("--autotest also needs --test-layout split and --replay <clips folder>")
        }
        return options
    }
}

/// The developer switches in force for this run. Set once, before the app
/// starts, and only read afterwards.
public enum TestMode {
    public private(set) static var options = LaunchOptions()
    /// The script that goes with the recorded footage (`--replay`).
    public private(set) static var scenario: Scenario?
    /// The state file an automated run uses instead of the user's own.
    public private(set) static var stateFileURL: URL?
    private static var temporaryFolder: URL?

    /// Puts the switches into force. Returns what is wrong in words when the
    /// run cannot go ahead (a bad command line, footage that cannot be read,
    /// a results folder that cannot be made), nil when all is well.
    public static func activate(_ launch: LaunchOptions) -> String? {
        if let problem = launch.problems.first { return problem }
        var loaded: Scenario?
        if let folder = launch.replayFolder {
            let file = URL(fileURLWithPath: folder).appendingPathComponent("scenario.json")
            do {
                loaded = try Scenario.load(from: file)
            } catch let error as Scenario.LoadError {
                return error.description
            } catch {
                return "\(file.path) could not be read"
            }
        }
        var state: URL?
        var temporary: URL?
        if let folder = launch.autotestFolder {
            do {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: folder), withIntermediateDirectories: true
                )
            } catch {
                return "the results folder \(folder) could not be made: \(error.localizedDescription)"
            }
            // A fresh file in a fresh folder: the run starts from nothing and
            // the user's own settings and calibrations are never read or written.
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("lookleap-autotest-\(UUID().uuidString)")
            temporary = scratch
            state = scratch.appendingPathComponent("state.json")
        }
        options = launch
        scenario = loaded
        stateFileURL = state
        temporaryFolder = temporary
        return nil
    }

    /// Removes the automated run's temporary state file again.
    public static func removeTemporaryState() {
        if let folder = temporaryFolder {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// `--test-layout split`: the two halves of one real display, reported as two
/// displays. The cursor really moves between them, so the whole chain from
/// picture to cursor can be exercised on a machine with a single display.
public enum TestLayout {
    public static let leftID = "test-left"
    public static let rightID = "test-right"

    public static func isTestScreen(_ id: String) -> Bool {
        id == leftID || id == rightID
    }

    /// The two halves of `display` (global display coordinates, origin at the
    /// top-left). They share an edge and together cover the display exactly.
    public static func halves(of display: ScreenRect) -> ScreenLayout {
        let leftWidth = (display.width / 2).rounded(.down)
        let left = ScreenRect(x: display.x, y: display.y, width: leftWidth, height: display.height)
        let right = ScreenRect(
            x: display.x + leftWidth, y: display.y,
            width: display.width - leftWidth, height: display.height
        )
        return ScreenLayout(screens: [
            // The left half holds the display's top-left corner, the origin of
            // the coordinate space, so it plays the part of the main display.
            ScreenInfo(id: leftID, name: "Left half", frame: left, isMain: true),
            ScreenInfo(id: rightID, name: "Right half", frame: right, isMain: false),
        ])
    }
}
