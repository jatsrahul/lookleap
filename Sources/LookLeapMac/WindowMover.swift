import AppKit
import ApplicationServices
import LookLeapCore

/// Where a window goes when it is sent to another display. Only arithmetic
/// on rectangles, so it can be checked without a window.
enum WindowPlacement {
    /// The part two rectangles share, or nil when they do not overlap.
    static func overlap(_ a: ScreenRect, _ b: ScreenRect) -> ScreenRect? {
        let left = max(a.x, b.x)
        let top = max(a.y, b.y)
        let right = min(a.maxX, b.maxX)
        let bottom = min(a.maxY, b.maxY)
        guard right > left, bottom > top else { return nil }
        return ScreenRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The frame for `window`, which sits on a display whose usable area is
    /// `source`, once it is moved to a display whose usable area is `target`.
    ///
    /// The window keeps its size unless the new display is too small for it,
    /// and keeps its place: a window at the left edge lands at the left
    /// edge, one in the middle lands in the middle, one a third of the way
    /// down lands a third of the way down. It always ends up wholly inside
    /// `target`.
    static func frame(for window: ScreenRect, from source: ScreenRect, to target: ScreenRect) -> ScreenRect {
        let width = min(window.width, target.width)
        let height = min(window.height, target.height)

        /// How far along the free room the window sits: 0 at the near edge,
        /// 1 at the far edge, the middle when it has no room to move.
        func share(_ position: Double, _ size: Double, _ start: Double, _ room: Double) -> Double {
            let free = room - size
            guard free > 0 else { return 0.5 }
            return min(max((position - start) / free, 0), 1)
        }
        let across = share(window.x, window.width, source.x, source.width)
        let down = share(window.y, window.height, source.y, source.height)
        return ScreenRect(
            x: (target.x + across * (target.width - width)).rounded(),
            y: (target.y + down * (target.height - height)).rounded(),
            width: width, height: height
        )
    }
}

/// "Send window": moves the frontmost app's focused window to another
/// display. Needs the permission LookLeap calls "Window control" (macOS:
/// Accessibility); without it nothing happens. Nothing about the window is
/// read but its position and size.
enum WindowMover {
    /// What became of a request to send a window.
    enum Outcome: Equatable {
        case moved
        case notAllowed
        case noWindow
        case alreadyThere
        case refused
    }

    /// Moves the frontmost app's focused window to `target`, unless it is
    /// already there.
    @discardableResult
    static func sendFrontWindow(to target: ScreenInfo, in layout: ScreenLayout) -> Outcome {
        guard AXIsProcessTrusted() else { return .notAllowed }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return .noWindow }
        let app = AXUIElementCreateApplication(front.processIdentifier)

        var found: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &found) == .success,
              let raw = found, CFGetTypeID(raw) == AXUIElementGetTypeID()
        else { return .noWindow }
        let window = unsafeBitCast(raw, to: AXUIElement.self)

        guard let position = point(of: window), let size = size(of: window),
              size.width > 0, size.height > 0
        else { return .noWindow }
        let frame = ScreenRect(
            x: Double(position.x), y: Double(position.y),
            width: Double(size.width), height: Double(size.height)
        )
        // The display a window is on is the one that holds its middle.
        guard let current = layout.screen(containing: frame.center), current.id != target.id else {
            return .alreadyThere
        }
        let source = ScreenProvider.visibleFrame(of: current) ?? current.frame
        let destination = ScreenProvider.visibleFrame(of: target) ?? target.frame
        let wanted = WindowPlacement.frame(for: frame, from: source, to: destination)

        // Size first when the window has to shrink, so that it fits where it
        // is going; then the place; then the size once more, because some
        // apps limit a window's size to the display it is on at that moment.
        let resizes = wanted.width != frame.width || wanted.height != frame.height
        if resizes { set(size: wanted, of: window) }
        let moved = set(position: wanted, of: window)
        if resizes { set(size: wanted, of: window) }
        return moved ? .moved : .refused
    }

    private static func point(of window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
              let raw = value, CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(of window: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success,
              let raw = value, CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgSize, &size) else { return nil }
        return size
    }

    @discardableResult
    private static func set(position frame: ScreenRect, of window: AXUIElement) -> Bool {
        var point = CGPoint(x: frame.x, y: frame.y)
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    private static func set(size frame: ScreenRect, of window: AXUIElement) -> Bool {
        var size = CGSize(width: frame.width, height: frame.height)
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }
}
