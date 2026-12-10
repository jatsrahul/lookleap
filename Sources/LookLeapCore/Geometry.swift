import Foundation

/// A point in global display coordinates (origin at the top-left corner of the
/// primary display, y grows downward), measured in points.
public struct ScreenPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: ScreenPoint) -> Double {
        let dx = x - other.x
        let dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// An axis-aligned rectangle in global display coordinates.
public struct ScreenRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var center: ScreenPoint { ScreenPoint(x: x + width / 2, y: y + height / 2) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// Half-open containment, so that two screens sharing an edge never both
    /// claim the same point.
    public func contains(_ p: ScreenPoint) -> Bool {
        p.x >= x && p.x < maxX && p.y >= y && p.y < maxY
    }

    /// The point at normalised position (u, v), where (0, 0) is the top-left
    /// corner and (1, 1) the bottom-right corner.
    public func point(u: Double, v: Double) -> ScreenPoint {
        ScreenPoint(x: x + u * width, y: y + v * height)
    }

    /// The normalised position of `p` inside the rectangle, clamped to 0...1.
    public func normalised(_ p: ScreenPoint) -> (u: Double, v: Double) {
        guard width > 0, height > 0 else { return (0.5, 0.5) }
        let u = min(max((p.x - x) / width, 0), 1)
        let v = min(max((p.y - y) / height, 0), 1)
        return (u, v)
    }

    /// `p` moved inside the rectangle, keeping `inset` points away from every edge.
    public func clamped(_ p: ScreenPoint, inset: Double = 0) -> ScreenPoint {
        let i = max(0, min(inset, min(width, height) / 2))
        return ScreenPoint(
            x: min(max(p.x, x + i), maxX - i - 1),
            y: min(max(p.y, y + i), maxY - i - 1)
        )
    }

    /// Distance from `p` to the nearest point of the rectangle (0 when inside).
    public func distance(to p: ScreenPoint) -> Double {
        let dx = max(x - p.x, 0, p.x - maxX)
        let dy = max(y - p.y, 0, p.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// One display as the operating system reports it.
public struct ScreenInfo: Codable, Equatable, Hashable, Sendable {
    /// A key that stays the same for a physical display across restarts.
    public var id: String
    /// The name shown to the user, for example "Built-in Retina Display".
    public var name: String
    /// The display's frame in global display coordinates.
    public var frame: ScreenRect
    public var isMain: Bool

    public init(id: String, name: String, frame: ScreenRect, isMain: Bool = false) {
        self.id = id
        self.name = name
        self.frame = frame
        self.isMain = isMain
    }
}

/// The current arrangement of displays.
public struct ScreenLayout: Equatable, Sendable {
    public var screens: [ScreenInfo]

    public init(screens: [ScreenInfo]) {
        self.screens = screens
    }

    public func screen(withID id: String) -> ScreenInfo? {
        screens.first { $0.id == id }
    }

    /// The screen that contains `p`, or the nearest one when `p` lies in a gap.
    public func screen(containing p: ScreenPoint) -> ScreenInfo? {
        if let hit = screens.first(where: { $0.frame.contains(p) }) { return hit }
        return screens.min { $0.frame.distance(to: p) < $1.frame.distance(to: p) }
    }

    /// A stable description of the arrangement. A calibration belongs to one
    /// signature: plugging in a display or moving one in System Settings
    /// produces a different signature and therefore asks for its own calibration.
    public var signature: String {
        screens
            .map { s in
                "\(s.id)@\(Int(s.frame.x.rounded())),\(Int(s.frame.y.rounded())),"
                    + "\(Int(s.frame.width.rounded()))x\(Int(s.frame.height.rounded()))"
            }
            .sorted()
            .joined(separator: "|")
    }
}
