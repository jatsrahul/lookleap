import AVFoundation
import Foundation
import LookLeapCore

public struct CameraDevice: Equatable {
    public let id: String
    public let name: String
}

/// Owns the camera. Frames are analysed on a background queue and only the
/// resulting numbers are handed on; no frame is kept, written or sent anywhere.
public final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    public enum Failure: Error, CustomStringConvertible {
        case noCamera
        case cannotOpen(String)

        public var description: String {
            switch self {
            case .noCamera: return "No camera found."
            case .cannotOpen(let why): return "The camera could not be opened: \(why)"
            }
        }
    }

    /// Called on the main queue for every analysed frame; the sample is nil
    /// when no face was found.
    public var onReading: ((FaceSample?, TimeInterval) -> Void)?
    /// Called on the main queue when the list of cameras changes.
    public var onDevicesChanged: (() -> Void)?
    /// Called on the main queue when the running camera stops by itself
    /// (unplugged, taken by the system).
    public var onInterrupted: (() -> Void)?

    public let session = AVCaptureSession()
    public private(set) var isRunning = false
    public private(set) var activeDeviceID: String?

    private let sessionQueue = DispatchQueue(label: "com.jatsrahul.lookleap.session")
    private let videoQueue = DispatchQueue(label: "com.jatsrahul.lookleap.video", qos: .userInitiated)
    private let analyzer = FaceAnalyzer()
    private let gate = FrameGate()
    private let lock = NSLock()
    private var interval: TimeInterval = 0.1
    private var nextAnalysis: TimeInterval = 0
    private var gateEnabled = false
    private var urgent = false
    /// Smoothed time one face analysis takes on this Mac, in seconds.
    private var analysisCost: TimeInterval = 0

    /// The largest share of one processor core that face analysis may use:
    /// a fifth while the user rests on a display, half for the fraction of a
    /// second in which a look is being confirmed. On a slow Mac this makes
    /// LookLeap analyse fewer frames rather than use more power.
    static let restingDuty = 0.2
    static let urgentDuty = 0.5
    /// The shortest time between two analyses that can be asked for: every
    /// picture of a camera that delivers thirty a second.
    public static let everyFrameInterval: TimeInterval = 1.0 / 30.0
    // Touched only on the video queue.
    private var lastSample: FaceSample?
    private var analysed = 0
    private var reused = 0
    private var observers: [NSObjectProtocol] = []
    /// True while the camera should deliver its full number of pictures a
    /// second instead of fifteen. Guarded by `lock`.
    private var wantsFullFrameRate = false
    // Touched only on the session queue.
    private var openDevice: AVCaptureDevice?
    /// The time between two pictures at the camera's own, full rate. Kept
    /// while the camera is held to fifteen pictures a second, so that the
    /// full rate can be given back.
    private var fullRateFrameDuration: CMTime?

    public override init() {
        super.init()
        let center = NotificationCenter.default
        for name in ["AVCaptureDeviceWasConnectedNotification", "AVCaptureDeviceWasDisconnectedNotification"] {
            observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) {
                [weak self] _ in self?.devicesChanged()
            })
        }
        observers.append(center.addObserver(
            forName: Notification.Name("AVCaptureSessionRuntimeErrorNotification"), object: session, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            self.stop()
            self.onInterrupted?()
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Devices

    private static func discoverySession() -> AVCaptureDevice.DiscoverySession {
        // Raw names keep this compiling against older SDKs, where the newer
        // device types do not exist as symbols.
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if #available(macOS 14.0, *) {
            types.append(AVCaptureDevice.DeviceType(rawValue: "AVCaptureDeviceTypeExternal"))
            types.append(AVCaptureDevice.DeviceType(rawValue: "AVCaptureDeviceTypeContinuityCamera"))
        } else {
            types.append(AVCaptureDevice.DeviceType(rawValue: "AVCaptureDeviceTypeExternalUnknown"))
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
    }

    /// Every camera the Mac can see: built-in, USB and iPhone (Continuity Camera).
    public static func devices() -> [CameraDevice] {
        var seen = Set<String>()
        var list: [CameraDevice] = []
        for device in discoverySession().devices where !seen.contains(device.uniqueID) {
            seen.insert(device.uniqueID)
            list.append(CameraDevice(id: device.uniqueID, name: device.localizedName))
        }
        return list
    }

    public static func defaultDeviceID() -> String? {
        AVCaptureDevice.default(for: .video)?.uniqueID ?? devices().first?.id
    }

    /// The camera a setting refers to: the chosen one if it is connected,
    /// otherwise the system default.
    public static func resolve(_ preferred: String?) -> String? {
        if let id = preferred, devices().contains(where: { $0.id == id }) { return id }
        return defaultDeviceID()
    }

    private func devicesChanged() {
        if isRunning, let id = activeDeviceID, !CameraManager.devices().contains(where: { $0.id == id }) {
            stop()
            onInterrupted?()
        }
        onDevicesChanged?()
    }

    // MARK: Running

    /// Sets how often a frame is analysed. Frames in between are dropped
    /// unread. `urgent` is true while a look is being confirmed or a
    /// calibration dot is being measured.
    public func setAnalysisInterval(_ seconds: TimeInterval, urgent: Bool = false) {
        lock.lock()
        interval = max(seconds, 1.0 / 30.0)
        self.urgent = urgent
        // A shorter interval takes effect at once.
        nextAnalysis = min(nextAnalysis, AppInfo.now + CameraManager.spacing(
            interval: interval, cost: analysisCost, urgent: urgent
        ))
        lock.unlock()
    }

    /// The time from one analysis to the next: the wanted interval, stretched
    /// when analysis is so slow that the wanted rate would exceed its share
    /// of the processor.
    static func spacing(interval: TimeInterval, cost: TimeInterval, urgent: Bool) -> TimeInterval {
        let capped = cost / (urgent ? urgentDuty : restingDuty)
        return max(interval * 0.9, min(capped, urgent ? slowestUrgentSpacing : slowestRestingSpacing))
    }

    /// However slow analysis is, LookLeap still looks at least five times a
    /// second at rest and ten times a second while a look is being confirmed.
    /// Without this floor a very slow machine (measured: 93 ms per analysis on
    /// a virtual Mac) was held to two looks a second and followed a glance
    /// seconds late, which is worse for the user than the power it saved.
    static let slowestRestingSpacing: TimeInterval = 0.2
    static let slowestUrgentSpacing: TimeInterval = 0.1

    /// The first analyses after the camera starts are many times slower than
    /// the rest, because the vision models are still being loaded. They are
    /// left out of the measured cost, or the cap on processor share would
    /// slow LookLeap down for the first seconds every time the camera comes on.
    static let warmUpAnalyses = 2

    /// Folds one measured analysis time into the smoothed cost. `analysedBefore`
    /// is how many analyses ran since the camera started, not counting this one.
    /// The cost falls quickly and rises slowly, and one slow frame counts for
    /// little: a single hiccup must not hold the app back for seconds, while a
    /// Mac that really is slow still ends up analysing fewer frames.
    static func updatedCost(_ cost: TimeInterval, took: TimeInterval, analysedBefore: Int) -> TimeInterval {
        guard analysedBefore >= warmUpAnalyses else { return 0 }
        guard cost > 0 else { return took }
        if took < cost { return 0.5 * cost + 0.5 * took }
        return 0.8 * cost + 0.2 * min(took, 3 * cost + 0.005)
    }

    /// How long one face analysis takes on this Mac, in milliseconds (0 until measured).
    public var analysisMilliseconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return analysisCost * 1000
    }

    /// Lets the camera skip face analysis for frames in which nothing moved,
    /// repeating the last reading instead. Off during calibration and while a
    /// look is being confirmed, when every frame has to be measured afresh.
    public func setStillFrameReuse(_ enabled: Bool) {
        lock.lock()
        gateEnabled = enabled
        lock.unlock()
    }

    /// How many frames were analysed and how many were answered from the last
    /// analysis since the camera started.
    public var frameCounts: (analysed: Int, reused: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (analysed, reused)
    }

    /// Opens `deviceID` and starts delivering readings. Safe to call again
    /// with another camera.
    public func start(deviceID: String, completion: @escaping (Result<Void, Failure>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let result = self.configure(deviceID: deviceID)
            if case .success = result {
                self.session.startRunning()
            }
            DispatchQueue.main.async {
                if case .success = result {
                    self.isRunning = true
                    self.activeDeviceID = deviceID
                }
                completion(result)
            }
        }
    }

    public func stop() {
        isRunning = false
        activeDeviceID = nil
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.openDevice = nil
            self.fullRateFrameDuration = nil
            if self.session.isRunning { self.session.stopRunning() }
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs { self.session.removeOutput(output) }
            self.session.commitConfiguration()
        }
    }

    private func configure(deviceID: String) -> Result<Void, Failure> {
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { return .failure(.noCamera) }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            return .failure(.cannotOpen(error.localizedDescription))
        }
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for old in session.inputs { session.removeInput(old) }
        for old in session.outputs { session.removeOutput(old) }
        // A small picture is plenty for a face at arm's length and costs the least.
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return .failure(.cannotOpen("the camera is not available"))
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // Brightness in its own plane makes the still-frame check cheap.
        let wanted = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if output.availableVideoPixelFormatTypes.contains(wanted) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: wanted]
        }
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return .failure(.cannotOpen("the camera's video cannot be read"))
        }
        session.addOutput(output)
        session.commitConfiguration()
        openDevice = device
        fullRateFrameDuration = nil
        applyFrameRate()
        lock.lock()
        nextAnalysis = 0
        analysed = 0
        reused = 0
        analysisCost = 0
        lock.unlock()
        videoQueue.async { [weak self] in
            self?.gate.reset()
            self?.lastSample = nil
        }
        return .success(())
    }

    /// Says whether the camera should deliver every picture it can. Watching
    /// for blinks needs twenty or more analyses a second, which fifteen
    /// pictures a second cannot give. Off (the state the app starts in), the
    /// camera is held to fifteen, as it always was.
    public func setFullFrameRate(_ on: Bool) {
        lock.lock()
        let changed = wantsFullFrameRate != on
        wantsFullFrameRate = on
        lock.unlock()
        guard changed else { return }
        sessionQueue.async { [weak self] in self?.applyFrameRate() }
    }

    /// Gives the open camera the frame rate that is wanted now. Runs on the
    /// session queue.
    private func applyFrameRate() {
        guard let device = openDevice else { return }
        lock.lock()
        let full = wantsFullFrameRate
        lock.unlock()
        if full {
            restoreFrameRate(of: device)
        } else {
            lowerFrameRate(of: device)
        }
    }

    /// Asks the camera for 15 frames a second when it offers that rate.
    /// That is plenty for following a look from display to display; only
    /// watching for blinks needs more (see `setFullFrameRate`).
    private func lowerFrameRate(of device: AVCaptureDevice) {
        // Already held to fifteen.
        guard fullRateFrameDuration == nil else { return }
        let wanted = 15.0
        let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= wanted && wanted <= $0.maxFrameRate && $0.minFrameRate < $0.maxFrameRate
        }
        guard supported else { return }
        do {
            try device.lockForConfiguration()
            fullRateFrameDuration = device.activeVideoMinFrameDuration
            let duration = CMTime(value: 1, timescale: 15)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // The camera keeps its own rate; frames in between are dropped.
        }
    }

    /// Lets the camera run at its own full rate again, the one it had before
    /// it was held to fifteen, and keeps it there (a camera left to choose
    /// slows down in dim light, just when blinks are hardest to see). A
    /// camera that was never held to fifteen already runs at its own rate.
    private func restoreFrameRate(of device: AVCaptureDevice) {
        guard let duration = fullRateFrameDuration else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
            fullRateFrameDuration = nil
        } catch {
            // The camera stays at fifteen; blinks are then timed less finely.
        }
    }

    // MARK: Frames

    public func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        process(pixelBuffer)
    }

    /// The one path every frame takes, whether the camera delivered it or it
    /// was read from recorded footage: the rate limit decides whether the
    /// frame is looked at at all, the still-frame gate whether it has to be
    /// analysed again, the analyzer turns it into numbers, and the reading is
    /// handed to `onReading` on the main queue. Runs on the video queue.
    private func process(_ pixelBuffer: CVPixelBuffer) {
        let now = AppInfo.now
        lock.lock()
        let due = now >= nextAnalysis
        if due {
            nextAnalysis = now + CameraManager.spacing(interval: interval, cost: analysisCost, urgent: urgent)
        }
        let mayReuse = gateEnabled
        lock.unlock()
        guard due else { return }

        var sample: FaceSample?
        if mayReuse, gate.isUnchanged(pixelBuffer, at: now) {
            // Nothing moved: the last reading still holds.
            if var repeated = lastSample {
                repeated.time = now
                sample = repeated
            }
            lock.lock()
            reused += 1
            lock.unlock()
        } else {
            sample = analyzer.analyze(pixelBuffer: pixelBuffer, time: now)
            let took = AppInfo.now - now
            lastSample = sample
            gate.remember(pixelBuffer, faceBox: analyzer.lastFaceBox, at: now)
            lock.lock()
            analysisCost = CameraManager.updatedCost(analysisCost, took: took, analysedBefore: analysed)
            analysed += 1
            lock.unlock()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.onReading?(sample, now)
        }
    }

    // MARK: Recorded footage (developer switch --replay)

    /// Starts delivering readings without opening a camera: the frames come
    /// from `submit(replayFrame:then:)` instead. Everything after the frame's
    /// arrival is the same as for a camera. `deviceID` is the name the
    /// footage goes by wherever a camera's ID is expected.
    public func startReplay(deviceID: String) {
        lock.lock()
        nextAnalysis = 0
        analysed = 0
        reused = 0
        analysisCost = 0
        lock.unlock()
        videoQueue.async { [weak self] in
            self?.gate.reset()
            self?.lastSample = nil
        }
        isRunning = true
        activeDeviceID = deviceID
    }

    /// Hands one recorded frame to the same path camera frames take. `done`
    /// is called on the main queue once the frame has been dealt with: after
    /// its reading (if the rate limit let it through) has been delivered.
    public func submit(replayFrame pixelBuffer: CVPixelBuffer, then done: @escaping () -> Void) {
        videoQueue.async { [weak self] in
            self?.process(pixelBuffer)
            // Queued behind the reading, which `process` put on the main queue first.
            DispatchQueue.main.async { done() }
        }
    }
}
