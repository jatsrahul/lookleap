import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Reads recorded frames from disk and turns them into what the camera
/// delivers: a pixel buffer.
enum ReplayFrames {
    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The picture as a BGRA pixel buffer of the same size. A real buffer
    /// (rather than handing the analyzer the picture itself) means a replayed
    /// frame also goes through the still-frame gate, which reads pixel buffers.
    static func pixelBuffer(from image: CGImage) -> CVPixelBuffer? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var made: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &made
        )
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}

/// One frame of footage and the label of whoever asked for it to be played.
struct ReplayFrame {
    let url: URL
    /// The step of the scenario the frame belongs to, or
    /// `ReplaySource.calibrationTag` for calibration footage.
    let tag: Int
}

/// Recorded footage in place of the camera (developer switch `--replay`).
///
/// Ten times a second (the footage's own rate) it reads the next frame and
/// hands it to `deliver`, which leads into the same path camera frames take.
/// What is played: while a calibration is on, the stretch of footage in which
/// the person looks at the screen being calibrated; otherwise the playlist
/// set with `play`, which may bring a rate of its own (the blink footage has
/// 24 pictures a second). With nothing to play no frame is delivered, like a
/// camera that sends none. Everything here runs on the main thread.
final class ReplaySource {
    /// What the footage goes by wherever a camera's ID or name is expected.
    static let cameraID = "replay-footage"
    static let cameraName = "Recorded footage"
    static let calibrationTag = -1

    let folder: URL
    let scenario: Scenario

    /// Where a frame goes. The closure it is given must be called on the main
    /// thread once the frame has been dealt with.
    var deliver: ((CVPixelBuffer, @escaping () -> Void) -> Void)?
    /// Asked before every frame: the number of the screen (1 = leftmost) whose
    /// calibration footage should be shown now, or nil when no calibration is on.
    var calibrationScreen: (() -> Int?)?
    /// Asked before every calibration frame, when set: other footage to show
    /// for the dot on display in place of its screen's own stretch, or nil
    /// for the usual one. The automated run uses it to let a second person
    /// "look at" some of a screen's dots.
    var calibrationStandIn: (() -> [URL]?)?
    /// Called just before a frame is handed on.
    var onFrameShown: ((ReplayFrame) -> Void)?
    /// Called once a frame has been dealt with: analysed or dropped, and its
    /// reading (if any) passed to the app.
    var onFrameHandled: ((ReplayFrame) -> Void)?

    /// The frame shown last, for the live preview.
    private(set) var lastImage: CGImage?
    /// Frames that could not be read from disk.
    private(set) var unreadableFrames: [String] = []

    private var timer: Timer?
    /// Frames a second the timer runs at: the scenario's, or the playlist's own.
    private var rate: Double
    private var playlist: [ReplayFrame] = []
    private var position = 0
    private var loops = false
    private var calibrationFrames: [Int: [URL]] = [:]
    private var calibrationNumber = 0
    private var calibrationPosition = 0
    /// Frames handed on and not yet dealt with, oldest first.
    private var inFlight: [ReplayFrame] = []

    init(folder: URL, scenario: Scenario) {
        self.folder = folder
        self.scenario = scenario
        self.rate = ReplaySource.usableRate(scenario.framesPerSecond)
        for (number, stretch) in scenario.calibration {
            calibrationFrames[number] = Scenario.frameURLs(of: stretch, in: folder)
        }
    }

    var isRunning: Bool { timer != nil }

    /// The label of the frame whose reading the app receives next. A cursor
    /// jump belongs to this frame, however long the analysis took.
    var tagInFlight: Int? { inFlight.first?.tag }

    /// A rate that a timer can run at; ten a second when none is given.
    private static func usableRate(_ wanted: Double) -> Double {
        wanted > 0 ? wanted : 10
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / rate, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Sets what is played while no calibration is on. `loop` starts again
    /// from the first frame after the last. `framesPerSecond` is the rate of
    /// this footage when it is not the scenario's.
    func play(_ frames: [ReplayFrame], loop: Bool, framesPerSecond: Double? = nil) {
        playlist = frames
        position = 0
        loops = loop
        let wanted = ReplaySource.usableRate(framesPerSecond ?? scenario.framesPerSecond)
        if wanted != rate {
            rate = wanted
            // A running timer keeps its old beat; start a new one.
            if timer != nil {
                stop()
                start()
            }
        }
    }

    /// Every step of the scenario, one after the other. With `--replay` alone
    /// this is played round and round, so the app can be tried by hand.
    func framesOfAllSteps() -> [ReplayFrame] {
        var frames: [ReplayFrame] = []
        for (index, step) in scenario.steps.enumerated() {
            for url in Scenario.frameURLs(of: step.stretch, in: folder) {
                frames.append(ReplayFrame(url: url, tag: index))
            }
        }
        return frames
    }

    private func tick() {
        var screen: Int?
        if let ask = calibrationScreen { screen = ask() }

        let frame: ReplayFrame
        if let number = screen {
            var frames = calibrationFrames[number] ?? []
            var footage = number
            if let other = calibrationStandIn?(), !other.isEmpty {
                // Other footage for this dot, with a number of its own so
                // that it too starts from its beginning.
                frames = other
                footage = -number
            }
            guard !frames.isEmpty else { return }
            // Each screen's stretch starts from its beginning and then keeps
            // going round for as long as that screen's dots last.
            if footage != calibrationNumber {
                calibrationNumber = footage
                calibrationPosition = 0
            }
            frame = ReplayFrame(
                url: frames[calibrationPosition % frames.count], tag: ReplaySource.calibrationTag
            )
            calibrationPosition += 1
        } else if position < playlist.count {
            calibrationNumber = 0
            frame = playlist[position]
            position += 1
            if position >= playlist.count, loops { position = 0 }
        } else {
            calibrationNumber = 0
            return
        }
        show(frame)
    }

    private func show(_ frame: ReplayFrame) {
        onFrameShown?(frame)
        guard let deliver = deliver,
              let image = ReplayFrames.image(at: frame.url),
              let buffer = ReplayFrames.pixelBuffer(from: image)
        else {
            // A frame that cannot be read is skipped, and whoever is counting
            // frames is still told that it is done with.
            unreadableFrames.append(frame.url.lastPathComponent)
            onFrameHandled?(frame)
            return
        }
        lastImage = image
        inFlight.append(frame)
        deliver(buffer) { [weak self] in
            guard let self = self else { return }
            if !self.inFlight.isEmpty { self.inFlight.removeFirst() }
            self.onFrameHandled?(frame)
        }
    }
}
