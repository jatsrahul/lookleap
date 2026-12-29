import AppKit
import LookLeapCore

/// A borderless window that can still take key presses.
final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// What one calibration window should currently show.
struct CalibrationScene {
    enum Content {
        case intro
        /// `progress` runs 0...1 while the eyes settle, then `fill` 0...1 while frames are collected.
        case dot(u: Double, v: Double, settle: Double, fill: Double)
        case elsewhere(screenName: String)
        case message(title: String, body: String)
    }

    var content: Content
    var footer: String
    /// The text of the first page. It says how many dots there will be.
    var introText = CalibrationText.intro(detail: .standard)
}

/// The wording of the calibration pages that depends on how many dots are
/// shown. Kept apart from the drawing so that a test can check it.
enum CalibrationText {
    /// The first page.
    static func intro(detail: CalibrationDetail) -> String {
        "Sit the way you normally work. A dot will appear on each display in turn.\n"
            + "Look at each dot the way you naturally would: turn your head as much as you "
            + "usually do, no more and no less.\n\n"
            + (detail == .precise
                ? "Nine dots per screen, about twenty seconds each."
                : "It takes about ten seconds per display.")
            + "\n\n"
            + "Press Space to start.  Esc cancels."
    }

    /// "Dot 7 of 18"
    static func counter(dot index: Int, of count: Int) -> String {
        "Dot \(index + 1) of \(count)"
    }

    /// The line at the bottom while a dot is on display.
    static func footer(dot index: Int, of count: Int) -> String {
        counter(dot: index, of: count) + "   ·   Esc cancels"
    }
}

final class CalibrationView: NSView {
    var scene = CalibrationScene(content: .intro, footer: "") {
        didSet { needsDisplay = true }
    }

    // Top-left origin, like the (u, v) of a calibration dot.
    override var isFlipped: Bool { true }

    private func text(_ string: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat = 1) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 6
        return NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            .paragraphStyle: style,
        ])
    }

    private func drawCentered(title: String, body: String) {
        let width = min(bounds.width - 120, 760)
        let titleText = text(title, size: 34, weight: .semibold)
        let bodyText = text(body, size: 19, weight: .regular, alpha: 0.85)
        let bodyHeight = bodyText.boundingRect(
            with: NSSize(width: width, height: 2000), options: [.usesLineFragmentOrigin]
        ).height
        let total = 48 + 24 + bodyHeight
        let top = (bounds.height - total) / 2
        let x = (bounds.width - width) / 2
        titleText.draw(in: NSRect(x: x, y: top, width: width, height: 48))
        bodyText.draw(in: NSRect(x: x, y: top + 72, width: width, height: bodyHeight + 8))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.07, alpha: 0.96).setFill()
        bounds.fill()

        switch scene.content {
        case .intro:
            drawCentered(title: "Teach LookLeap your screens", body: scene.introText)
        case .message(let title, let body):
            drawCentered(title: title, body: body)
        case .elsewhere(let screenName):
            text("Look at the dot on \(screenName)", size: 22, weight: .regular, alpha: 0.45)
                .draw(in: NSRect(x: 40, y: bounds.height / 2 - 16, width: bounds.width - 80, height: 40))
        case .dot(let u, let v, let settle, let fill):
            let centre = NSPoint(x: bounds.width * u, y: bounds.height * v)
            // A ring that closes in on the dot while the eyes settle.
            let ringRadius = 70 - 46 * CGFloat(min(max(settle, 0), 1))
            let ring = NSBezierPath(ovalIn: NSRect(
                x: centre.x - ringRadius, y: centre.y - ringRadius,
                width: ringRadius * 2, height: ringRadius * 2
            ))
            ring.lineWidth = 3
            NSColor.white.withAlphaComponent(0.35).setStroke()
            ring.stroke()
            // An arc that fills while frames are collected.
            if fill > 0 {
                let arc = NSBezierPath()
                arc.appendArc(
                    withCenter: centre, radius: 24, startAngle: -90,
                    endAngle: -90 + 360 * CGFloat(min(fill, 1)), clockwise: false
                )
                arc.lineWidth = 5
                NSColor.systemTeal.setStroke()
                arc.stroke()
            }
            let dotRadius: CGFloat = 11
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(
                x: centre.x - dotRadius, y: centre.y - dotRadius,
                width: dotRadius * 2, height: dotRadius * 2
            )).fill()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: centre.x - 3, y: centre.y - 3, width: 6, height: 6)).fill()
        }

        if !scene.footer.isEmpty {
            text(scene.footer, size: 15, weight: .regular, alpha: 0.6)
                .draw(in: NSRect(x: 40, y: bounds.height - 56, width: bounds.width - 80, height: 24))
        }
    }
}

/// Runs the calibration: shows the dots, collects the camera's readings for
/// each one and fits the model. The camera is driven by the caller, which
/// forwards every reading to `handle(sample:)`.
public final class CalibrationController {
    private enum Phase {
        case intro
        case settling(index: Int, since: TimeInterval)
        case collecting(index: Int, since: TimeInterval)
        case result(GazeModel, CalibrationQuality)
        case failed(String)
    }

    /// Called once, with the new profile or nil when cancelled.
    public var onFinish: ((CalibrationProfile?) -> Void)?

    private let layout: ScreenLayout
    private let cameraID: String
    private let detail: CalibrationDetail
    private let points: [CalibrationPoint]
    private var recorder: CalibrationRecorder
    private var phase: Phase = .intro
    private var retries = 0
    private var lastFace: TimeInterval = AppInfo.now
    private var windows: [(screenID: String, window: NSWindow, view: CalibrationView)] = []
    private var timer: Timer?
    private var keyMonitor: Any?
    private var finished = false

    static let settleTime: TimeInterval = 0.9
    static let collectTime: TimeInterval = 1.3
    static let extraTime: TimeInterval = 3.0
    static let maxRetriesPerDot = 2

    /// The time the calibration goes by. A test puts its own clock here and
    /// walks through the dots without waiting for them.
    var clock: () -> TimeInterval = { AppInfo.now }

    /// `detail` says how many dots each display gets: five (`.standard`) for
    /// telling the displays apart, nine (`.precise`) for that and for where on
    /// a display the user looks. Every calibration the user makes has nine, so
    /// that a feature switched on later never finds one that is too coarse.
    public init(layout: ScreenLayout, cameraID: String, detail: CalibrationDetail = .precise) {
        self.layout = layout
        self.cameraID = cameraID
        self.detail = detail
        self.points = CalibrationPlan.points(for: layout, detail: detail)
        self.recorder = CalibrationRecorder(points: points)
    }

    /// A finished calibration that is good enough is saved by itself after
    /// this long. Leaving the result page with the wrong key used to lose it.
    static let savesItselfAfter: TimeInterval = 10
    private var resultSince: TimeInterval = 0

    /// How many dots this calibration shows in all.
    var dotCount: Int { points.count }

    public func begin() {
        for info in layout.screens {
            // One window per display. In a split test layout a "display" is
            // half of the main display, and the window covers that half.
            guard let frame = ScreenProvider.appKitFrame(of: info) else { continue }
            let window = KeyableWindow(
                contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.setFrame(frame, display: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = CalibrationView(frame: NSRect(origin: .zero, size: frame.size))
            window.contentView = view
            windows.append((screenID: info.id, window: window as NSWindow, view: view))
        }
        NSApp.activate(ignoringOtherApps: true)
        for entry in windows { entry.window.orderFrontRegardless() }
        windows.first?.window.makeKeyAndOrderFront(nil)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            if event.type == .leftMouseDown {
                self?.accept()
            } else {
                self?.key(event.keyCode)
            }
            return nil
        }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        render()
    }

    /// True while frames are wanted at the full rate.
    public var isActive: Bool { !finished }

    public func handle(sample: FaceSample?) {
        guard let sample = sample else { return }
        lastFace = clock()
        if case .collecting(let index, _) = phase {
            recorder.add(sample, toPoint: index)
        }
    }

    public func cancel() {
        finish(with: nil)
    }

    // MARK: Entry points for the automated end-to-end run

    /// The pages the calibration goes through, as an automated run sees them.
    enum Stage: String {
        case intro, settling, collecting, result, failed
    }

    /// Where the calibration stands.
    struct Status {
        var stage: Stage
        /// The dot on display (counted from 0) and the screen it is on.
        var dotIndex: Int?
        var dotScreenID: String?
        /// 0...1: how far the current dot's settling or collecting has got.
        var fraction: Double
        /// The result, once there is one.
        var quality: CalibrationQuality?
        /// Why it failed, when it did.
        var failure: String?
    }

    var status: Status {
        let now = clock()
        switch phase {
        case .intro:
            return Status(stage: .intro, dotIndex: nil, dotScreenID: nil, fraction: 0, quality: nil, failure: nil)
        case .settling(let index, let since):
            return Status(
                stage: .settling, dotIndex: index, dotScreenID: points[index].screenID,
                fraction: min(max((now - since) / CalibrationController.settleTime, 0), 1),
                quality: nil, failure: nil
            )
        case .collecting(let index, let since):
            return Status(
                stage: .collecting, dotIndex: index, dotScreenID: points[index].screenID,
                fraction: min(max((now - since) / CalibrationController.collectTime, 0), 1),
                quality: nil, failure: nil
            )
        case .result(_, let quality):
            return Status(stage: .result, dotIndex: nil, dotScreenID: nil, fraction: 1, quality: quality, failure: nil)
        case .failed(let why):
            return Status(stage: .failed, dotIndex: nil, dotScreenID: nil, fraction: 1, quality: nil, failure: why)
        }
    }

    /// The screen of the dot on display, or nil when no dot is showing.
    var currentDotScreenID: String? {
        status.dotScreenID
    }

    /// The dot on display, or nil when no dot is showing.
    var currentDot: CalibrationPoint? {
        guard let index = status.dotIndex, points.indices.contains(index) else { return nil }
        return points[index]
    }

    /// Does exactly what pressing the key with this code does (49 Space,
    /// 36 Return, 15 R, 53 Esc). The automated run steers the real
    /// calibration with it; no result is made up.
    func simulateKey(_ code: UInt16) {
        key(code)
    }

    /// The view that covers `screenID`, for the automated run's pictures.
    func view(onScreen screenID: String) -> NSView? {
        for entry in windows where entry.screenID == screenID {
            return entry.view
        }
        return nil
    }

    // MARK: Flow

    private func key(_ code: UInt16) {
        switch code {
        case 53:  // Esc
            finish(with: nil)
        case 49:  // Space
            if case .intro = phase { startDot(0) } else { accept() }
        case 15:  // R
            switch phase {
            case .result, .failed: restart()
            default: break
            }
        case 36, 76:  // Return, Enter
            accept()
        default:
            break
        }
    }

    /// Saves the result, if there is one.
    private func accept() {
        guard case .result(let model, let quality) = phase else { return }
        finish(with: CalibrationProfile(
            layoutSignature: layout.signature, cameraID: cameraID, createdAt: Date(),
            model: model, quality: quality
        ))
    }

    /// The seconds left until the result saves itself, or nil when it does
    /// not: a poor one should be repeated, not kept.
    private var secondsUntilSaved: Int? {
        guard case .result(_, let quality) = phase, quality.grade != .poor else { return nil }
        return max(Int((CalibrationController.savesItselfAfter - (clock() - resultSince)).rounded(.up)), 0)
    }

    private func restart() {
        recorder = CalibrationRecorder(points: points)
        retries = 0
        phase = .intro
        render()
    }

    private func startDot(_ index: Int) {
        guard index < points.count else {
            fit()
            return
        }
        recorder.clear(point: index)
        phase = .settling(index: index, since: clock())
        render()
    }

    /// One beat of the calibration's own timer: moves on from settling to
    /// collecting and from one dot to the next when their time is up. A test
    /// calls it directly, with its own clock.
    func tick() {
        let now = clock()
        switch phase {
        case .settling(let index, let since):
            if now - since >= CalibrationController.settleTime {
                phase = .collecting(index: index, since: now)
            }
        case .collecting(let index, let since):
            let elapsed = now - since
            if elapsed >= CalibrationController.collectTime, recorder.hasEnough(forPoint: index) {
                retries = 0
                startDot(index + 1)
                return
            }
            if elapsed >= CalibrationController.collectTime + CalibrationController.extraTime {
                if retries < CalibrationController.maxRetriesPerDot {
                    retries += 1
                    startDot(index)
                    return
                }
                phase = .failed(
                    "The camera could not see your face clearly enough.\n\n"
                        + "Check that the right camera is chosen, that it points at you and that "
                        + "your face is lit from the front or the side, not from behind."
                )
            }
        case .result:
            if secondsUntilSaved == 0 {
                accept()
                return
            }
        default:
            break
        }
        render()
    }

    private func fit() {
        switch GazeModel.train(recorder: recorder) {
        case .success(let fit):
            phase = .result(fit.model, fit.quality)
            resultSince = clock()
        case .failure(let error):
            phase = .failed(error.description)
        }
        render()
    }

    private func finish(with profile: CalibrationProfile?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        for entry in windows { entry.window.orderOut(nil) }
        windows.removeAll()
        onFinish?(profile)
    }

    // MARK: Drawing

    private func name(of screenID: String) -> String {
        layout.screen(withID: screenID)?.name ?? "the other display"
    }

    private func render() {
        let now = clock()
        let faceMissing = now - lastFace > 1.5
        for entry in windows {
            var scene = CalibrationScene(content: .intro, footer: "")
            scene.introText = CalibrationText.intro(detail: detail)
            switch phase {
            case .intro:
                scene.content = .intro
            case .settling(let index, let since):
                let point = points[index]
                if point.screenID == entry.screenID {
                    let progress = (now - since) / CalibrationController.settleTime
                    scene.content = .dot(u: point.u, v: point.v, settle: progress, fill: 0)
                } else {
                    scene.content = .elsewhere(screenName: name(of: point.screenID))
                }
                scene.footer = CalibrationText.footer(dot: index, of: points.count)
            case .collecting(let index, let since):
                let point = points[index]
                if point.screenID == entry.screenID {
                    let progress = (now - since) / CalibrationController.collectTime
                    scene.content = .dot(u: point.u, v: point.v, settle: 1, fill: progress)
                } else {
                    scene.content = .elsewhere(screenName: name(of: point.screenID))
                }
                scene.footer = faceMissing
                    ? "Can't see your face. Check the camera and the light."
                    : CalibrationText.footer(dot: index, of: points.count)
            case .result(_, let quality):
                var lines: [String] = []
                for screen in layout.screens {
                    if let share = quality.perScreen[screen.id] {
                        lines.append("\(screen.name): \(Int((share * 100).rounded()))%")
                    }
                }
                let advice: String
                switch quality.grade {
                case .excellent: advice = "The screens are easy to tell apart."
                case .good: advice = "Reliable. The short wait before a jump filters out the odd wrong frame."
                case .fair: advice = "It will work, with an occasional late or missed jump. Better light on your face helps."
                case .poor: advice = "Try again with more light on your face, or move the camera so it sees you head-on."
                }
                let percent = Int((quality.accuracy * 100).rounded())
                let title = "Calibration: \(quality.grade.rawValue.capitalized) (\(percent)%)"
                var ending = "Press Return to save it anyway."
                if let left = secondsUntilSaved { ending = "Saving in \(left)…  Press Return to save now." }
                ending += "  R to try again.  Esc to throw it away."
                lines.append("")
                lines.append(advice)
                lines.append("")
                lines.append(ending)
                scene.content = .message(title: title, body: lines.joined(separator: "\n"))
            case .failed(let why):
                scene.content = .message(
                    title: "Calibration didn't work",
                    body: why + "\n\nPress R to try again or Esc to close."
                )
            }
            entry.view.scene = scene
        }
    }
}
