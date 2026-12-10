import AppKit
import AVFoundation
import LookLeapCore
import QuartzCore

/// A ring that closes in on the cursor for a moment after a jump, so the eye
/// finds it at once. The window ignores the mouse and never takes focus.
public final class JumpHighlight {
    private var window: NSWindow?
    private let size: CGFloat = 140

    public init() {}

    public func flash(at p: ScreenPoint) {
        let centre = ScreenProvider.appKitPoint(fromGlobal: p)
        let frame = NSRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
        let window = self.window ?? makeWindow()
        self.window = window
        window.setFrame(frame, display: false)
        guard let layer = window.contentView?.layer else { return }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }

        let ring = CAShapeLayer()
        ring.frame = CGRect(x: 0, y: 0, width: size, height: size)
        let radius: CGFloat = 56
        ring.path = CGPath(
            ellipseIn: CGRect(x: size / 2 - radius, y: size / 2 - radius, width: radius * 2, height: radius * 2),
            transform: nil
        )
        ring.fillColor = NSColor.clear.cgColor
        ring.strokeColor = NSColor.systemTeal.cgColor
        ring.lineWidth = 4
        ring.opacity = 0
        layer.addSublayer(ring)

        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1.0
        shrink.toValue = 0.25
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.95
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = 0.38
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = true
        ring.add(group, forKey: "flash")

        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            // Another flash may have started in the meantime; it reorders the window itself.
            if ring.superlayer != nil, self?.window?.contentView?.layer?.sublayers?.last === ring {
                self?.window?.orderOut(nil)
            }
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.wantsLayer = true
        window.contentView = view
        return window
    }
}

/// A small window that shows what the camera sees and what LookLeap makes of
/// it. For checking the camera angle and for troubleshooting.
public final class LivePreviewWindow: NSObject, NSWindowDelegate {
    public var onClose: (() -> Void)?
    public private(set) var isVisible = false

    private var window: NSWindow?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var videoView: NSView?
    private var footageLayer: CALayer?
    private let label = NSTextField(labelWithString: "")

    public func show(session: AVCaptureSession) {
        if window == nil { build(session: session) }
        isVisible = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func update(lines: [String]) {
        guard isVisible else { return }
        label.stringValue = lines.joined(separator: "\n")
    }

    public func close() {
        window?.close()
    }

    /// The window's content, for the automated run's pictures.
    var contentView: NSView? { window?.contentView }

    /// Shows a frame of recorded footage where the camera picture would be.
    /// With `--replay` there is no camera, so this is what LookLeap "sees".
    func showFootage(_ frame: CGImage) {
        guard isVisible, let host = videoView?.layer else { return }
        // No fading from one frame to the next.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let layer: CALayer
        if let existing = footageLayer {
            layer = existing
        } else {
            layer = CALayer()
            layer.frame = host.bounds
            layer.contentsGravity = .resizeAspect
            host.addSublayer(layer)
            footageLayer = layer
        }
        layer.contents = frame
        CATransaction.commit()
    }

    public func windowWillClose(_ notification: Notification) {
        isVisible = false
        onClose?()
    }

    private func build(session: AVCaptureSession) {
        // Room under the picture for the text lines: three more than before
        // the eye features had lines of their own.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 620),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        window.title = "LookLeap Live Preview"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 620))
        let video = NSView(frame: NSRect(x: 0, y: 260, width: 480, height: 360))
        video.wantsLayer = true
        video.layer?.backgroundColor = NSColor.black.cgColor
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.frame = video.bounds
        preview.videoGravity = .resizeAspect
        video.layer?.addSublayer(preview)
        previewLayer = preview
        videoView = video
        content.addSubview(video)

        label.frame = NSRect(x: 16, y: 12, width: 448, height: 236)
        label.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        content.addSubview(label)

        window.contentView = content
        self.window = window
    }
}
