import AppKit
import CoreGraphics
import Foundation
import LookLeapCore

/// `LookLeap --selftest`: checks the parts that can be checked without a
/// person in front of a camera, prints a JSON report and exits non-zero on a
/// failure. Used by the build workflow and by `scripts/doctor.sh`.
public enum SelfTest {
    static func blankImage(width: Int = 640, height: Int = 480) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.45, green: 0.47, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    public static func run() -> Int32 {
        var report: [String: Any] = [:]
        var failures: [String] = []
        report["version"] = AppInfo.version.description
        report["macOS"] = ProcessInfo.processInfo.operatingSystemVersionString

        let layout = ScreenProvider.currentLayout()
        report["screens"] = layout.screens.map { screen in
            "\(screen.name): \(Int(screen.frame.width))x\(Int(screen.frame.height)) at "
                + "\(Int(screen.frame.x)),\(Int(screen.frame.y))"
        }

        // Cursor: move it, read it back, put it back.
        if let main = layout.screens.first(where: { $0.isMain }) ?? layout.screens.first {
            let original = CursorController.location()
            let target = ScreenPoint(x: (main.frame.center.x + 37).rounded(), y: (main.frame.center.y + 23).rounded())
            let started = DispatchTime.now().uptimeNanoseconds
            let accepted = CursorController.warp(to: target)
            let finished = DispatchTime.now().uptimeNanoseconds
            usleep(60_000)
            let landed = CursorController.location()
            CursorController.warp(to: original)
            report["cursorMoveMicroseconds"] = Double(finished - started) / 1000
            report["cursorLandedWithinPoints"] = landed.distance(to: target)
            if !accepted || landed.distance(to: target) > 2 { failures.append("cursor did not land where it was sent") }
        } else {
            report["cursor"] = "no display to test on"
        }

        // Vision: an empty frame must give "no face"; the sample face must be
        // found, looking roughly straight ahead; and a frame must be cheap.
        let analyzer = FaceAnalyzer()
        if let image = blankImage() {
            if analyzer.analyze(cgImage: image, time: 0) != nil {
                failures.append("a face was reported in an empty frame")
            }
        } else {
            failures.append("could not create a test frame")
        }
        if let face = SampleFace.image() {
            if let sample = analyzer.analyze(cgImage: face, time: 0) {
                report["visionSampleFaceYawDegrees"] = (sample[.yaw] * 180 / Double.pi).rounded()
                if abs(sample[.yaw]) > 0.35 { failures.append("the sample face was measured as turned away") }
                let runs = 15
                let started = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<runs { _ = analyzer.analyze(cgImage: face, time: 0) }
                let each = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000 / Double(runs)
                report["visionMillisecondsPerFrame"] = (each * 10).rounded() / 10
                // The resting rate this Mac will be held to, so that analysis
                // never takes more than a fifth of one processor core.
                let spacing = CameraManager.spacing(interval: 0.1, cost: each / 1000, urgent: false)
                report["restingAnalysesPerSecondOnThisMac"] = ((1 / spacing) * 10).rounded() / 10
            } else {
                failures.append("no face was found in the sample picture")
            }
        } else {
            failures.append("the sample picture could not be read")
        }

        report["cameras"] = CameraManager.devices().map { $0.name }
        report["cameraPermission"] = PermissionCenter.camera.rawValue
        report["accessibilityPermission"] = PermissionCenter.accessibilityGranted
        report["onBattery"] = PowerMonitor.onBattery
        report["stateFile"] = AppInfo.stateFileURL.path
        report["failures"] = failures

        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        return failures.isEmpty ? 0 : 1
    }
}
