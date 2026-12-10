import Foundation
@testable import LookLeapCore

// Simulated people for the "Assist" features: someone who looks at places on
// a display, someone who reaches for the mouse, and a pair of eyelids.
//
// Like the desk simulator this is a model, not a recording. It shows that the
// rules do what they are meant to do under noise, and it gives numbers that
// can be compared from one change to the next. It cannot show how well the
// features work on a real face. Two limits matter most and are spelled out
// where they apply: the simulated head always does the same share of every
// look, and the simulated deliberate blink is an assumption about how people
// will blink when they mean it.

enum AssistSimulator {
    // MARK: Calibration

    /// The camera frames of a calibration at the asked level of detail. With
    /// `.standard` this is `DeskSimulator.record`, frame for frame.
    static func record(desk: Desk, rng: inout SeededRNG, detail: CalibrationDetail) -> CalibrationRecorder {
        let points = CalibrationPlan.points(for: desk.layout, detail: detail)
        var recorder = CalibrationRecorder(points: points)
        var user = SimUser()
        var t = 0.0
        for (index, point) in points.enumerated() {
            guard let i = desk.screens.firstIndex(where: { $0.info.id == point.screenID }) else { continue }
            let a = desk.screens[i].angles(u: point.u, v: point.v)
            user.look(az: a.az, el: a.el)
            t += 0.8  // settle
            user.advance(to: t, desk: desk)
            for _ in 0..<24 {
                t += 0.05
                user.advance(to: t, desk: desk)
                if rng.uniform() < desk.dropout { continue }
                recorder.add(FaceSample(time: t, features: user.features(desk: desk, rng: &rng)), toPoint: index)
            }
        }
        return recorder
    }

    static func profile(desk: Desk, rng: inout SeededRNG, detail: CalibrationDetail) -> CalibrationProfile? {
        guard case .success(let fit) = GazeModel.train(recorder: record(desk: desk, rng: &rng, detail: detail)) else {
            return nil
        }
        return CalibrationProfile(
            layoutSignature: desk.layout.signature, cameraID: "sim", createdAt: Date(timeIntervalSince1970: 0),
            model: fit.model, quality: fit.quality
        )
    }

    /// The value below which the share `p` of `values` lies.
    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(Int(p * Double(sorted.count)), sorted.count - 1)]
    }

    // MARK: The person

    /// Someone at a desk who looks where they are told. With `headShare` set,
    /// the share of each look that the head does (the eyes do the rest) is
    /// drawn anew for every look, between these multiples of the desk's own
    /// share. Without it the head does the same share of every look, during
    /// calibration and afterwards, which is what the desk simulator assumes.
    struct Person {
        var desk: Desk
        var user = SimUser()
        var headShare: ClosedRange<Double>?
        private let shareX: Double
        private let shareY: Double

        init(desk: Desk, headShare: ClosedRange<Double>? = nil) {
            self.desk = desk
            self.headShare = headShare
            shareX = desk.headShareX
            shareY = desk.headShareY
        }

        mutating func look(screen: Int, u: Double, v: Double, rng: inout SeededRNG) {
            if let range = headShare {
                desk.headShareX = min(shareX * rng.uniform(range.lowerBound, range.upperBound), 1)
                desk.headShareY = min(shareY * rng.uniform(range.lowerBound, range.upperBound), 1)
            }
            let a = desk.screens[screen].angles(u: u, v: v)
            user.look(az: a.az, el: a.el)
        }

        /// What the camera measures at time `t`.
        mutating func frame(at t: Double, rng: inout SeededRNG) -> [Double] {
            user.advance(to: t, desk: desk)
            return user.features(desk: desk, rng: &rng)
        }
    }

    // MARK: Land where I look

    struct LandingResult {
        /// Looks at another display.
        var looks = 0
        /// Looks the cursor followed.
        var jumps = 0
        /// Jumps that landed at the estimate of the look.
        var landedByLook = 0
        /// For every such jump: the distance between where the cursor landed
        /// and where the person looked, as a share of the display's width.
        var errors: [Double] = []
        /// The same distance for the estimate one and a half seconds into the
        /// look, when the head has come to rest.
        var settledErrors: [Double] = []
        var featureSet = ""
    }

    /// Looks at random places on another display, one after the other, with
    /// "land where I look" on. `detail` is the calibration the person made.
    static func landing(
        desk: Desk, detail: CalibrationDetail, seed: UInt64, looks: Int, headShare: ClosedRange<Double>? = nil
    ) -> LandingResult {
        var result = LandingResult()
        var rng = SeededRNG(seed: seed)
        guard let profile = profile(desk: desk, rng: &rng, detail: detail) else { return result }
        result.featureSet = profile.quality.featureSet
        var settings = LookLeapSettings()
        settings.jumpTarget = .gaze
        var assistant = LookLeapAssistant(settings: settings, profile: profile)
        // Five dots are not trusted in the app. Here they are, to compare.
        assistant.placesLooksWithAnyPatch = true

        let layout = desk.layout
        var person = Person(desk: desk, headShare: headShare)
        var cursor = desk.screens[0].info.frame.center
        var t = 0.0

        /// Runs the session until `end`. Returns the first jump to `target`.
        func run(until end: Double, target: Int?, truth: ScreenPoint?) {
            var landed = false
            var settledTaken = false
            let start = t
            while t < end {
                let sample = FaceSample(time: t, features: person.frame(at: t, rng: &rng))
                let out = assistant.step(
                    sample: sample, now: t, environment: EngineContext(layout: layout, cursor: cursor)
                )
                if let jump = out.engine.jump {
                    cursor = jump.point
                    if let i = target, let aim = truth, !landed, jump.screenID == desk.screens[i].info.id {
                        landed = true
                        result.jumps += 1
                        if out.gaze?.point == jump.point {
                            result.landedByLook += 1
                            result.errors.append(jump.point.distance(to: aim) / desk.screens[i].info.frame.width)
                        }
                    }
                }
                if let i = target, let aim = truth, !settledTaken, t - start >= 1.5,
                   let look = out.gaze, look.screenID == desk.screens[i].info.id {
                    settledTaken = true
                    result.settledErrors.append(look.point.distance(to: aim) / desk.screens[i].info.frame.width)
                }
                t += out.nextInterval
            }
        }

        person.look(screen: 0, u: 0.5, v: 0.5, rng: &rng)
        run(until: 2, target: nil, truth: nil)
        for _ in 0..<looks {
            let here = desk.screens.firstIndex { $0.info.id == layout.screen(containing: cursor)?.id } ?? 0
            var next = rng.pick(desk.screens.count)
            if next == here { next = (next + 1) % desk.screens.count }
            let u = rng.uniform(0.05, 0.95)
            let v = rng.uniform(0.05, 0.95)
            person.look(screen: next, u: u, v: v, rng: &rng)
            result.looks += 1
            run(until: t + rng.uniform(2.5, 5), target: next, truth: desk.screens[next].info.frame.point(u: u, v: v))
        }
        return result
    }

    // MARK: Touch to appear

    struct TouchResult {
        /// Times the hand reached for the mouse while the person looked at a
        /// place at least three tenths of the display's width from the cursor.
        var far = 0
        /// Of those: the cursor appeared somewhere.
        var farAppeared = 0
        /// Of those: it appeared within a quarter of the display's width of the look.
        var farAppearedNear = 0
        /// Where it appeared: distance from the look, as a share of the width.
        var errors: [Double] = []
        /// Times the hand reached for the mouse while the person had been
        /// looking at the cursor all along.
        var near = 0
        /// Of those: the cursor was moved. Every one of these is a fault.
        var nearAppeared = 0
        /// Times the cursor was moved while nobody touched the mouse, or more
        /// than once for one reach. Always a fault.
        var untouched = 0
        /// Reaches that do not count either way, because the engine had
        /// jumped the cursor to another display while the person waited.
        var spoiltByJump = 0
        /// Steps in which a jump and an appearance came together. Always a fault.
        var jumpAndWarpTogether = 0
    }

    /// Someone who works inside one display: looks at a place, rests, reaches
    /// for the mouse and brings the cursor there; then looks at the cursor
    /// for a while and reaches for the mouse again without looking elsewhere.
    static func touch(
        desk: Desk, seed: UInt64, trials: Int, headShare: ClosedRange<Double>? = nil
    ) -> TouchResult {
        var result = TouchResult()
        var rng = SeededRNG(seed: seed)
        guard let profile = profile(desk: desk, rng: &rng, detail: .precise) else { return result }
        var settings = LookLeapSettings()
        settings.warpOnTouch = true
        var assistant = LookLeapAssistant(settings: settings, profile: profile)

        let layout = desk.layout
        var person = Person(desk: desk, headShare: headShare)
        var cursor = desk.screens[0].info.frame.center
        var t = 0.0
        /// When the hand last moved the mouse.
        var handMoved = -Double.infinity
        /// Jumps by the engine since the counter was last set to zero.
        var jumps = 0

        /// Runs until `end`. While `moving`, the hand is moving the mouse.
        /// Returns the point at which the cursor appeared in the first step
        /// of the movement, if it did.
        func run(until end: Double, moving: Bool) -> ScreenPoint? {
            var first = true
            var appeared: ScreenPoint?
            while t < end {
                if moving {
                    // The hand nudges the cursor a few points along.
                    handMoved = t
                    cursor = layout.screen(containing: cursor)?.frame.clamped(
                        ScreenPoint(x: cursor.x + 3, y: cursor.y + 1), inset: 6
                    ) ?? cursor
                }
                let sample = FaceSample(time: t, features: person.frame(at: t, rng: &rng))
                let activity = HandActivity(secondsSinceMouseMove: t - handMoved)
                let out = assistant.step(
                    sample: sample, now: t,
                    environment: EngineContext(layout: layout, cursor: cursor, activity: activity)
                )
                if out.engine.jump != nil, out.warp != nil { result.jumpAndWarpTogether += 1 }
                if let jump = out.engine.jump {
                    cursor = jump.point
                    jumps += 1
                }
                if let warp = out.warp {
                    if moving, first { appeared = warp } else { result.untouched += 1 }
                    cursor = warp
                }
                first = false
                t += out.nextInterval
            }
            return appeared
        }

        var screen = 0
        person.look(screen: screen, u: 0.5, v: 0.5, rng: &rng)
        _ = run(until: 2, moving: false)
        for trial in 0..<trials {
            if trial % 8 == 7, desk.screens.count > 1 {
                // Now and then the work moves to another display; the engine
                // takes the cursor along.
                screen = (screen + 1 + rng.pick(desk.screens.count - 1)) % desk.screens.count
                person.look(screen: screen, u: rng.uniform(0.2, 0.8), v: rng.uniform(0.2, 0.8), rng: &rng)
                _ = run(until: t + 3, moving: false)
                continue
            }
            let frame = desk.screens[screen].info.frame
            if layout.screen(containing: cursor)?.id != desk.screens[screen].info.id {
                // The cursor is not on the display the person works on (it
                // did not follow, or a jump took it away): bring it over by hand.
                cursor = frame.center
                handMoved = t
                _ = run(until: t + 2, moving: false)
            }

            // A look at a place far from the cursor, then the hand.
            var u = 0.5, v = 0.5
            var aim = frame.center
            for _ in 0..<50 {
                u = rng.uniform(0.05, 0.95)
                v = rng.uniform(0.05, 0.95)
                aim = frame.point(u: u, v: v)
                if aim.distance(to: cursor) >= 0.3 * frame.width { break }
            }
            person.look(screen: screen, u: u, v: v, rng: &rng)
            jumps = 0
            _ = run(until: t + rng.uniform(0.9, 2.5), moving: false)
            if jumps > 0 {
                result.spoiltByJump += 1
                _ = run(until: t + 0.5, moving: true)
            } else {
                result.far += 1
                if let appeared = run(until: t + 0.5, moving: true) {
                    result.farAppeared += 1
                    let error = appeared.distance(to: aim) / frame.width
                    result.errors.append(error)
                    if error <= 0.25 { result.farAppearedNear += 1 }
                }
            }
            // The hand finishes the job: the cursor is where the person looks.
            cursor = frame.clamped(ScreenPoint(x: aim.x.rounded(), y: aim.y.rounded()), inset: 6)
            handMoved = t

            // The person goes on looking at the cursor, or right beside it,
            // then reaches for the mouse again.
            let here = frame.normalised(cursor)
            person.look(
                screen: screen,
                u: min(max(here.u + rng.uniform(-0.04, 0.04), 0), 1),
                v: min(max(here.v + rng.uniform(-0.04, 0.04), 0), 1), rng: &rng
            )
            jumps = 0
            _ = run(until: t + rng.uniform(0.9, 2.5), moving: false)
            if jumps > 0 {
                result.spoiltByJump += 1
                _ = run(until: t + 0.5, moving: true)
            } else {
                result.near += 1
                if run(until: t + 0.5, moving: true) != nil { result.nearAppeared += 1 }
            }
        }
        return result
    }

    // MARK: Eyelids

    /// One blink of a simulated eyelid: it comes down, stays down, comes up.
    struct LidBlink {
        var start: Double
        /// Seconds the lid takes to come down.
        var down: Double
        /// Seconds it stays down.
        var shut: Double
        /// Seconds it takes to come back up.
        var up: Double
        /// How far it comes down: 1 closes the eye, less is a partial blink.
        var depth: Double

        var end: Double { start + down + shut + up }

        /// How far down the lid is at time `t`: 0 open, 1 closed.
        func closure(at t: Double) -> Double {
            let x = t - start
            if x <= 0 || x >= down + shut + up { return 0 }
            if x < down {
                // Slow, fast, slow.
                let s = x / down
                return depth * s * s * (3 - 2 * s)
            }
            if x < down + shut { return depth }
            // Up quickly at first, then ever more slowly: the last bit of
            // opening takes as long as all the rest.
            let s = (x - down - shut) / up
            return depth * (1 - s) * (1 - s)
        }
    }

    /// A blink nobody meant. Timings after VanderWerf et al. (J Neurophysiol
    /// 2003): down 92 ms (SD 17), up 242 ms (SD 55). The lids touch for 10 to
    /// 50 ms; one blink in ten is slow and one in fifty (`longShare`) is a
    /// long, drowsy one. Almost half of all blinks at a screen do not close
    /// the eye fully.
    static func spontaneousBlink(at start: Double, longShare: Double = 0.02, rng: inout SeededRNG) -> LidBlink {
        let down = min(max(0.092 + 0.017 * rng.normal(), 0.05), 0.15)
        let up = min(max(0.242 + 0.055 * rng.normal(), 0.12), 0.45)
        let kind = rng.uniform()
        let shut = kind < 0.90 - longShare
            ? rng.uniform(0.01, 0.05)
            : (kind < 1 - longShare ? rng.uniform(0.05, 0.15) : rng.uniform(0.15, 0.5))
        let depth = rng.uniform() < 0.55 ? 1.0 : rng.uniform(0.3, 0.95)
        return LidBlink(start: start, down: down, shut: shut, up: up, depth: depth)
    }

    /// A blink somebody meant: a full closure, quicker down and up than a
    /// spontaneous one (88 and 187 ms in the same study). `hold` says how long
    /// the eyes are kept shut.
    static func deliberateBlink(at start: Double, hold: Double, rng: inout SeededRNG) -> LidBlink {
        let down = min(max(0.088 + 0.013 * rng.normal(), 0.05), 0.13)
        let up = min(max(0.187 + 0.034 * rng.normal(), 0.11), 0.30)
        return LidBlink(start: start, down: down, shut: hold, up: up, depth: 1)
    }

    /// Hours of blinking without meaning anything by it, at `perMinute`
    /// blinks a minute. One blink in twenty is followed by a second one
    /// within a third of a second (a natural pair); the other pauses are
    /// spread widely, most of them short and a few very long, as measured
    /// pauses between blinks are.
    static func spontaneousBlinks(
        hours: Double, perMinute: Double, longShare: Double = 0.02, rng: inout SeededRNG
    ) -> [LidBlink] {
        var blinks: [LidBlink] = []
        let end = hours * 3600
        // The pause is 0.3 s plus a log-normal time whose mean is chosen so
        // that the rate comes out as asked. A blink lasts about 0.36 s.
        let pairShare = 0.05
        let meanPause = 60 / perMinute - 0.36
        let wide = (meanPause - pairShare * 0.215) / (1 - pairShare) - 0.3
        let sigma = 0.9
        let mu = log(wide) - sigma * sigma / 2
        var t = 1.0
        while t < end {
            let blink = spontaneousBlink(at: t, longShare: longShare, rng: &rng)
            blinks.append(blink)
            let pause = rng.uniform() < pairShare
                ? rng.uniform(0.08, 0.35)
                : 0.3 + exp(mu + sigma * rng.normal())
            t = blink.end + pause
        }
        return blinks
    }

    /// What the camera reads from a pair of eyelids: `eyeOpenness` for a
    /// stream of blinks, sampled `rate` times a second.
    struct EyeCamera {
        /// Readings per second.
        var rate: Double
        /// What open eyes read. It wanders a little as the person shifts.
        var open = 0.30
        /// What fully shut eyes read, as a share of open: the outline of a
        /// shut eye still has some height.
        var floor = 0.25
        /// Wobble of a reading, as a share of it.
        var noise = 0.05
        /// Share of readings the analyzer cannot give.
        var missing = 0.02

        /// Calls `body` with every reading from `start` to `end`.
        func watch(
            _ blinks: [LidBlink], from start: Double, to end: Double, rng: inout SeededRNG,
            _ body: (_ openness: Double?, _ time: Double) -> Void
        ) {
            var index = 0
            var frame = 0
            while true {
                // Frames do not arrive on the dot.
                let t = start + Double(frame) / rate + rng.uniform(-0.003, 0.003)
                frame += 1
                if t >= end { break }
                while index < blinks.count, blinks[index].end < t { index += 1 }
                let closure = index < blinks.count ? blinks[index].closure(at: t) : 0
                let usual = open * (1 + 0.08 * sin(2 * Double.pi * t / 97))
                let reading = usual * (floor + (1 - floor) * (1 - closure)) * (1 + noise * rng.normal())
                body(rng.uniform() < missing ? nil : max(reading, 0), t)
            }
        }
    }

    struct BlinkCount {
        var hours = 0.0
        var blinks = 0
        /// Blinks the detector saw and timed.
        var seen: [Blink] = []
        /// Times the double-blink detector answered "two deliberate blinks".
        var doubleBlinks = 0
    }

    /// Hours of spontaneous blinking in front of the camera.
    static func spontaneous(
        hours: Double, rate: Double, seed: UInt64, perMinute: Double = 17, longShare: Double = 0.02
    ) -> BlinkCount {
        var rng = SeededRNG(seed: seed)
        let blinks = spontaneousBlinks(hours: hours, perMinute: perMinute, longShare: longShare, rng: &rng)
        var count = BlinkCount(hours: hours, blinks: blinks.count)
        var plain = BlinkDetector()
        var double = DoubleBlinkDetector()
        EyeCamera(rate: rate).watch(blinks, from: 0, to: hours * 3600, rng: &rng) { openness, time in
            if let blink = plain.note(openness: openness, at: time) { count.seen.append(blink) }
            if double.note(openness: openness, at: time) { count.doubleBlinks += 1 }
        }
        return count
    }

    /// `attempts` deliberate double blinks, each in front of a fresh detector
    /// after two seconds of open eyes. The eyes are held shut for `hold`
    /// seconds on average (SD `spread`, never less than `least`), and the
    /// second blink starts 0.05 to 0.35 s after the first is fully over.
    /// Returns how many were recognised.
    static func deliberate(
        attempts: Int, rate: Double, seed: UInt64, hold: Double, spread: Double, least: Double
    ) -> Int {
        var rng = SeededRNG(seed: seed)
        var recognised = 0
        for _ in 0..<attempts {
            let begin = 2 + rng.uniform(0, 0.1)
            let first = deliberateBlink(at: begin, hold: max(hold + spread * rng.normal(), least), rng: &rng)
            let second = deliberateBlink(
                at: first.end + rng.uniform(0.05, 0.35), hold: max(hold + spread * rng.normal(), least), rng: &rng
            )
            var detector = DoubleBlinkDetector()
            var times = 0
            EyeCamera(rate: rate).watch([first, second], from: 0, to: second.end + 1, rng: &rng) { openness, time in
                if detector.note(openness: openness, at: time) { times += 1 }
            }
            if times == 1 { recognised += 1 }
        }
        return recognised
    }
}
