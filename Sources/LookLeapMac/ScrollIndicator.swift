import AppKit
import LookLeapCore

/// The drawing of the pill: a dark rounded bar with one line of text.
final class ScrollPillView: NSView {
    static let height: CGFloat = 26
    static let sidePadding: CGFloat = 14

    let text: String

    init(text: String) {
        self.text = text
        let size = ScrollPillView.size(for: text)
        super.init(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private static func styled(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
    }

    /// As wide as its text needs, with room at both ends.
    static func size(for text: String) -> NSSize {
        let width = styled(text).size().width.rounded(.up) + 2 * sidePadding
        return NSSize(width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let bar = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: bounds.height / 2, yRadius: bounds.height / 2
        )
        NSColor(calibratedWhite: 0.07, alpha: 0.9).setFill()
        bar.fill()
        NSColor.systemTeal.setStroke()
        bar.lineWidth = 1.5
        bar.stroke()
        let label = ScrollPillView.styled(text)
        let size = label.size()
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// A small pill near the cursor that says scroll mode is on and how to leave
/// it. Built like the ring that marks a jump: the window lets every click
/// through and never takes focus.
public final class ScrollIndicator {
    /// How far below and to the right of the cursor the pill sits, so that
    /// it does not cover what the cursor points at.
    static let offset = 18.0

    private var window: NSWindow?
    private var pill: ScrollPillView?
    private var shownAt: ScreenPoint?
    public private(set) var isVisible = false
    private var showsText = ""
    private var hideAt: Timer?

    public init() {}

    /// The pill's top-left corner, in global display coordinates, for a
    /// cursor at `cursor` on a display with frame `display`: below and to
    /// the right of the cursor, or on the other side where the display ends.
    static func corner(cursor: ScreenPoint, width: Double, height: Double, display: ScreenRect?) -> ScreenPoint {
        var x = cursor.x + offset
        var y = cursor.y + offset
        if let display = display {
            if x + width > display.maxX { x = cursor.x - offset - width }
            if y + height > display.maxY { y = cursor.y - offset - height }
            x = min(max(x, display.x), max(display.maxX - width, display.x))
            y = min(max(y, display.y), max(display.maxY - height, display.y))
        }
        return ScreenPoint(x: x.rounded(), y: y.rounded())
    }

    /// Shows a short message in the pill for a moment, for example why a
    /// shortcut did nothing. A shortcut that fails without a word looks broken.
    public func say(_ text: String, near cursor: ScreenPoint, in layout: ScreenLayout) {
        show(text, near: cursor, in: layout)
        hideAt?.invalidate()
        let timer = Timer(timeInterval: 2.5, repeats: false) { [weak self] _ in self?.hide() }
        RunLoop.main.add(timer, forMode: .common)
        hideAt = timer
    }

    /// Shows the pill near the cursor, or moves it there when it is showing.
    public func show(
        _ text: String = PanelText.scrollPill, near cursor: ScreenPoint, in layout: ScreenLayout
    ) {
        if isVisible, shownAt == cursor, showsText == text { return }
        if showsText != text {
            window?.orderOut(nil)
            window = nil
            isVisible = false
            showsText = text
        }
        let window = self.window ?? makeWindow()
        self.window = window
        let size = window.frame.size
        let corner = ScrollIndicator.corner(
            cursor: cursor, width: Double(size.width), height: Double(size.height),
            display: layout.screen(containing: cursor)?.frame
        )
        // AppKit places a window by its bottom-left corner, measured upwards.
        let bottomLeft = ScreenProvider.appKitPoint(
            fromGlobal: ScreenPoint(x: corner.x, y: corner.y + Double(size.height))
        )
        window.setFrameOrigin(bottomLeft)
        shownAt = cursor
        if !isVisible {
            isVisible = true
            window.orderFrontRegardless()
        }
    }

    public func hide() {
        hideAt?.invalidate()
        hideAt = nil
        guard isVisible else { return }
        isVisible = false
        shownAt = nil
        window?.orderOut(nil)
    }

    /// The pill's own view while it is showing, for the automated run's picture.
    var contentView: NSView? { isVisible ? pill : nil }

    private func makeWindow() -> NSWindow {
        let view = ScrollPillView(text: showsText)
        let window = NSWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.contentView = view
        pill = view
        return window
    }
}
