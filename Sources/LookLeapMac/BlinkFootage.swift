import Foundation

/// The recorded blink footage in `Fixtures/blink` and what is known about it
/// (`truth.json`): for each clip its frames, and the stretches in which the
/// eyes are plainly shut and plainly open.
///
/// The unit tests and the automated end-to-end run both read the footage
/// through this type, so the two cannot disagree about which frames a clip
/// has. Nothing here touches the camera or the screen.
struct BlinkFootage {
    /// One clip: frames `from`...`to` of the folder with the clip's name.
    struct Clip: Equatable {
        var name: String
        var from: Int
        var to: Int
        /// Stretches of frames in which the eyes are plainly shut.
        var closed: [ClosedRange<Int>]
        /// Stretches of frames in which the eyes are plainly open.
        var open: [ClosedRange<Int>]

        /// Every frame number of the clip, in order.
        var frames: [Int] {
            to >= from ? Array(from...to) : []
        }

        func isClosed(_ frame: Int) -> Bool {
            closed.contains { $0.contains(frame) }
        }

        func isOpen(_ frame: Int) -> Bool {
            open.contains { $0.contains(frame) }
        }

        /// The first frame after the clip's `count`-th closure, counted from
        /// 1: the earliest moment that many blinks can have been seen. Nil
        /// when the clip has fewer closures.
        func firstFrame(afterClosure count: Int) -> Int? {
            guard count >= 1, count <= closed.count else { return nil }
            return closed[count - 1].upperBound + 1
        }
    }

    struct LoadError: Error, CustomStringConvertible {
        var description: String

        init(_ description: String) {
            self.description = description
        }
    }

    /// How many times in a row each picture of a blink clip is shown when
    /// the clip has to pass for a deliberate double blink.
    ///
    /// The clips show quick blinks: the eyes are shut for about a sixth of a
    /// second, as in a blink nobody means. The engine starts scroll mode
    /// only on two blinks that are held, a quarter of a second or more each,
    /// which is what tells them from ordinary blinking. Shown three times
    /// over, every picture lasts three times as long and the same blinks are
    /// held ones: about half a second each, still well short of eyes that
    /// are simply closed.
    static let deliberateHold = 3

    /// Where the clips' folders are.
    var folder: URL
    var framesPerSecond: Double
    var clips: [String: Clip]

    /// Reads `truth.json` in `folder`.
    static func load(from folder: URL) throws -> BlinkFootage {
        let file = folder.appendingPathComponent("truth.json")
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw LoadError("\(file.path) could not be read: \(error.localizedDescription)")
        }
        return try parse(data, folder: folder)
    }

    static func parse(_ data: Data, folder: URL) throws -> BlinkFootage {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any],
              let entries = json["clips"] as? [String: Any]
        else { throw LoadError("truth.json is not a JSON object with clips") }

        var clips: [String: Clip] = [:]
        for (name, value) in entries {
            guard let entry = value as? [String: Any],
                  let from = whole(entry["from"]), let to = whole(entry["to"]), from >= 1, to >= from,
                  let closed = ranges(entry["closed"]), let open = ranges(entry["open"])
            else { throw LoadError("truth.json: the clip \"\(name)\" cannot be read") }
            clips[name] = Clip(name: name, from: from, to: to, closed: closed, open: open)
        }
        guard !clips.isEmpty else { throw LoadError("truth.json has no clips") }
        let rate = number(json["framesPerSecond"]) ?? 24
        return BlinkFootage(folder: folder, framesPerSecond: rate > 0 ? rate : 24, clips: clips)
    }

    /// `<folder>/<clip>/fNNN.jpg`, the naming all of LookLeap's footage uses.
    func frameURL(clip: String, number: Int) -> URL {
        Scenario.frameURL(in: folder, clip: clip, number: number)
    }

    // MARK: Reading numbers

    /// A JSON number as a Double, whichever numeric type the parser chose for it.
    private static func number(_ value: Any?) -> Double? {
        if let exact = value as? Double { return exact }
        if let whole = value as? Int { return Double(whole) }
        if let boxed = value as? NSNumber { return boxed.doubleValue }
        return nil
    }

    private static func whole(_ value: Any?) -> Int? {
        if let exact = value as? Int { return exact }
        if let fraction = number(value), fraction == fraction.rounded(), abs(fraction) < 1_000_000 {
            return Int(fraction)
        }
        return nil
    }

    /// A list of [first, last] pairs as ranges of frame numbers.
    private static func ranges(_ value: Any?) -> [ClosedRange<Int>]? {
        guard let list = value as? [Any] else { return nil }
        var result: [ClosedRange<Int>] = []
        for item in list {
            guard let pair = item as? [Any], pair.count == 2,
                  let first = whole(pair[0]), let last = whole(pair[1]), last >= first
            else { return nil }
            result.append(first...last)
        }
        return result
    }
}
