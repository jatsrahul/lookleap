import Foundation
@testable import LookLeapCore

// A small model of a person at a desk, used to exercise the whole engine
// without a camera. It is a model, not a recording: it checks that the rules
// behave sensibly under noise, drop-outs and awkward camera positions, and it
// guards against regressions. It cannot prove accuracy on a real face.

struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func uniform() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * uniform() }

    /// Standard normal (Box-Muller).
    mutating func normal() -> Double {
        let u1 = max(uniform(), 1e-12)
        let u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }

    mutating func pick(_ n: Int) -> Int { min(Int(uniform() * Double(n)), n - 1) }
}

/// A display as the person sees it: a rectangle of viewing angles, in degrees.
/// Azimuth grows to the person's right, elevation grows upward.
struct SimScreen {
    var info: ScreenInfo
    var azimuth: ClosedRange<Double>
    var elevation: ClosedRange<Double>

    func angles(u: Double, v: Double) -> (az: Double, el: Double) {
        let az = azimuth.lowerBound + u * (azimuth.upperBound - azimuth.lowerBound)
        // v = 0 is the top edge.
        let el = elevation.upperBound - v * (elevation.upperBound - elevation.lowerBound)
        return (az, el)
    }
}

struct SensorNoise {
    var yaw = 1.5 * Double.pi / 180
    var pitch = 2.0 * Double.pi / 180
    var noseX = 0.015
    var noseY = 0.02
    var eyeX = 0.04
    var eyeY = 0.05
}

struct Desk {
    var name: String
    var screens: [SimScreen]
    /// Where the camera sits, as viewing angles from the person's head.
    var cameraAz = 0.0
    var cameraEl = 0.0
    /// Share of a gaze shift done by the head; the eyes do the rest.
    var headShareX = 0.7
    var headShareY = 0.6
    var noise = SensorNoise()
    /// If set, the detector's own yaw/pitch come in steps of this size (radians),
    /// as some detector versions report them.
    var poseStep: Double?
    /// Probability that a frame has no usable face.
    var dropout = 0.0
    /// Slow change of posture: amplitude in degrees.
    var postureDrift = 2.0
    /// A sudden change of posture on top of the slow one (the person leans
    /// back, or rolls the chair along): from `after` seconds into the session
    /// the head sits `azimuth` degrees further round, as the camera sees it.
    var postureShift: (after: Double, azimuth: Double)?
    /// If set, the sudden change of posture is undone at this many seconds
    /// into the session: the person sits as they did at first again.
    var postureShiftEnds: Double?
    /// A change of posture that creeps in instead of arriving at once (the
    /// person sinks into the chair over a quarter of an hour): nothing before
    /// `from` seconds, `azimuth` degrees from `to` seconds on, and a straight
    /// line in between.
    var postureRamp: (from: Double, to: Double, azimuth: Double)?

    var layout: ScreenLayout { ScreenLayout(screens: screens.map { $0.info }) }

    static func screen(_ id: String, x: Double, y: Double, w: Double, h: Double,
                       az: ClosedRange<Double>, el: ClosedRange<Double>) -> SimScreen {
        SimScreen(
            info: ScreenInfo(id: id, name: id, frame: ScreenRect(x: x, y: y, width: w, height: h)),
            azimuth: az, elevation: el
        )
    }

    /// Two 27-inch displays side by side, camera on top of the left one.
    static var twoSideBySide: Desk {
        Desk(name: "two_side_by_side", screens: [
            screen("L", x: 0, y: 0, w: 2560, h: 1440, az: -48...0, el: -14...14),
            screen("R", x: 2560, y: 0, w: 2560, h: 1440, az: 0...48, el: -14...14),
        ], cameraAz: -24, cameraEl: 16)
    }

    /// Three displays in an arc, camera on the middle one.
    static var threeScreens: Desk {
        Desk(name: "three_screens", screens: [
            screen("L", x: 0, y: 0, w: 1920, h: 1080, az: -66...(-22), el: -12...12),
            screen("M", x: 1920, y: 0, w: 2560, h: 1440, az: -22...22, el: -13...13),
            screen("R", x: 4480, y: 0, w: 1920, h: 1080, az: 22...66, el: -12...12),
        ], cameraAz: 0, cameraEl: 15)
    }

    /// A laptop under an external display, camera in the laptop lid.
    static var laptopBelowMonitor: Desk {
        Desk(name: "laptop_below_monitor", screens: [
            screen("TOP", x: 0, y: 0, w: 2560, h: 1440, az: -24...24, el: 0...27),
            screen("LAPTOP", x: 560, y: 1440, w: 1440, h: 900, az: -14...14, el: -24...(-6)),
        ], cameraAz: 0, cameraEl: -5)
    }

    /// A laptop on the left with an external display on the right, camera in
    /// the laptop lid, so the camera is far from the middle of the desk.
    static var cameraOffCentre: Desk {
        Desk(name: "camera_off_centre", screens: [
            screen("LAPTOP", x: 0, y: 300, w: 1440, h: 900, az: -40...(-12), el: -20...(-2)),
            screen("EXT", x: 1440, y: 0, w: 2560, h: 1440, az: -10...38, el: -12...16),
        ], cameraAz: -26, cameraEl: -1)
    }
}

/// The person: where they look, and where the head has got to.
struct SimUser {
    var gazeAz = 0.0
    var gazeEl = 0.0
    var headAz = 0.0
    var headEl = 0.0
    var time = 0.0
    /// The head follows the eyes with this time constant.
    var headTau = 0.16

    mutating func look(az: Double, el: Double) {
        gazeAz = az
        gazeEl = el
    }

    mutating func advance(to t: Double, desk: Desk) {
        let dt = max(t - time, 0)
        time = t
        let k = 1 - exp(-dt / headTau)
        headAz += (desk.headShareX * gazeAz - headAz) * k
        headEl += (desk.headShareY * gazeEl - headEl) * k
    }

    func features(desk: Desk, rng: inout SeededRNG) -> [Double] {
        let rad = Double.pi / 180
        let drift = desk.postureDrift * sin(2 * Double.pi * time / 300)
        var seenAz = headAz + drift
        if let shift = desk.postureShift, time >= shift.after,
           desk.postureShiftEnds.map({ time < $0 }) ?? true {
            seenAz += shift.azimuth
        }
        if let ramp = desk.postureRamp, time > ramp.from {
            seenAz += ramp.azimuth * min((time - ramp.from) / (ramp.to - ramp.from), 1)
        }
        // The camera measures the head relative to its own line of sight.
        let yawTrue = (seenAz - desk.cameraAz) * rad
        let pitchTrue = (headEl + 0.5 * drift - desk.cameraEl) * rad
        var yaw = yawTrue + desk.noise.yaw * rng.normal()
        var pitch = pitchTrue + desk.noise.pitch * rng.normal()
        if let step = desk.poseStep {
            yaw = (yaw / step).rounded() * step
            pitch = (pitch / step).rounded() * step
        }
        let noseX = 0.6 * sin(yawTrue) + desk.noise.noseX * rng.normal()
        let noseY = 0.55 + 0.6 * sin(pitchTrue) + desk.noise.noseY * rng.normal()
        // The eyes cover whatever the head has not yet done.
        let eyeAz = gazeAz - headAz
        let eyeEl = gazeEl - headEl
        let eyeX = 0.35 * (eyeAz / 45) + desk.noise.eyeX * rng.normal()
        let eyeY = 0.25 * (eyeEl / 30) + desk.noise.eyeY * rng.normal()
        return [yaw, pitch, noseX, noseY, eyeX, eyeY]
    }
}

/// What the person does with the mouse beyond the plain case, in which they
/// reach for it only when the cursor has not followed a look, put the cursor
/// exactly where they are looking and let go. Every value here makes the
/// session harder for learning from the mouse; the defaults leave a session
/// exactly as it was before these were added.
struct MouseHabits {
    /// How often the person carries the cursor to another display WITHOUT
    /// looking there (dragging a slider while watching the result on the other
    /// display, pushing the cursor out of the way): the chance of that at each
    /// longer look at a display on which the cursor already is. The hand then
    /// stays on the mouse for a few seconds; the eyes stay where they were.
    var blindCrossings = 0.0
    /// How far from the point they are looking at the hand puts the cursor
    /// down when it carries it across, as a share of the display's width and
    /// height (one standard deviation). Zero means exactly where they look.
    var aimSpread = 0.0
}

enum Looking: Equatable {
    case screen(Int, u: Double, v: Double)
    /// Away from every screen: a phone on the desk, a colleague, the door.
    case away(az: Double, el: Double)
}

struct Segment {
    var start: Double
    var end: Double
    var looking: Looking
    /// A glance too short to be meant as "work there now".
    var isGlance = false
}

struct SimResult {
    var opportunities = 0
    var followed = 0
    /// Jumps to a screen the person was not looking at.
    var strayJumps = 0
    /// Jumps to a screen the head merely swept across on the way to another
    /// one, corrected within the same look.
    var transitHops = 0
    var glanceJumps = 0
    var latencies: [Double] = []
    var hours = 0.0
    var grade: CalibrationGrade = .poor
    var featureSet = ""
    /// Every look the cursor should have followed: when it began and whether
    /// the engine followed it.
    var looks: [(start: Double, followed: Bool)] = []
    /// Times the person gave up waiting and moved the cursor across by hand.
    var handMoves = 0
    /// Dots the engine learned during the session.
    var learnedDots = 0
    /// Times the engine learned anything at all (it handed out a profile to save).
    var lessons = 0
    /// Times the person carried the cursor to another display without looking there.
    var blindCrossings = 0
    /// The engine's own count at the end of the session.
    var stats = JumpStats()

    var accuracy: Double { opportunities == 0 ? 1 : Double(followed) / Double(opportunities) }

    /// Followed looks and all looks among those that began at `start` seconds or later.
    func followed(from start: Double) -> (followed: Int, opportunities: Int) {
        let late = looks.filter { $0.start >= start }
        return (late.filter { $0.followed }.count, late.count)
    }
    var strayPerHour: Double { hours > 0 ? Double(strayJumps) / hours : 0 }

    func percentile(_ p: Double) -> Double {
        guard !latencies.isEmpty else { return 0 }
        let sorted = latencies.sorted()
        return sorted[min(Int(p * Double(sorted.count)), sorted.count - 1)]
    }
}

/// Lets a test watch a simulated session from the outside. Used to write the
/// files that the Windows engine is checked against.
struct SimObserver {
    /// Called once with everything the camera recorded during calibration.
    var calibrated: (CalibrationRecorder) -> Void = { _ in }
    /// Called after every engine step with what went in, what came out and
    /// the engine's statistics at that moment.
    var stepped: (FaceSample?, Double, EngineContext, EngineOutput, JumpStats) -> Void = { _, _, _, _, _ in }
}

enum DeskSimulator {
    /// Looks at every calibration dot in turn, as the calibration window asks.
    static func calibrate(desk: Desk, rng: inout SeededRNG, quick: Bool = false)
        -> Result<(model: GazeModel, quality: CalibrationQuality), CalibrationError>
    {
        GazeModel.train(recorder: record(desk: desk, rng: &rng, quick: quick))
    }

    /// The camera frames of a calibration, before anything is fitted to them.
    static func record(desk: Desk, rng: inout SeededRNG, quick: Bool = false) -> CalibrationRecorder {
        let points = CalibrationPlan.points(for: desk.layout, quick: quick)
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

    /// A working session: long looks at one screen, short glances at another,
    /// and now and then a look at something that is not a screen.
    static func script(desk: Desk, minutes: Double, rng: inout SeededRNG) -> [Segment] {
        var segments: [Segment] = []
        var t = 0.0
        var current = 0
        let end = minutes * 60
        while t < end {
            let roll = rng.uniform()
            if roll < 0.12 {
                // Phone on the desk in front of the keyboard, or someone at the door.
                let phone = rng.uniform() < 0.7
                let az = phone ? rng.uniform(-15, 15) : (rng.uniform() < 0.5 ? -95.0 : 95.0)
                let el = phone ? rng.uniform(-60, -48) : rng.uniform(-5, 10)
                let d = rng.uniform(1.0, 4.0)
                segments.append(Segment(start: t, end: t + d, looking: .away(az: az, el: el)))
                t += d
            } else if roll < 0.27, desk.screens.count > 1 {
                var other = rng.pick(desk.screens.count)
                if other == current { other = (other + 1) % desk.screens.count }
                let d = rng.uniform(0.06, 0.12)
                segments.append(Segment(
                    start: t, end: t + d,
                    looking: .screen(other, u: rng.uniform(0.2, 0.8), v: rng.uniform(0.2, 0.8)),
                    isGlance: true
                ))
                t += d
                // Back to where the person was working.
                let back = rng.uniform(1.5, 5)
                segments.append(Segment(
                    start: t, end: t + back,
                    looking: .screen(current, u: rng.uniform(0.1, 0.9), v: rng.uniform(0.1, 0.9))
                ))
                t += back
            } else {
                if rng.uniform() < 0.6, desk.screens.count > 1 {
                    var next = rng.pick(desk.screens.count)
                    if next == current { next = (next + 1) % desk.screens.count }
                    current = next
                }
                let d = rng.uniform(2.0, 12.0)
                segments.append(Segment(
                    start: t, end: t + d,
                    looking: .screen(current, u: rng.uniform(0.05, 0.95), v: rng.uniform(0.05, 0.95))
                ))
                t += d
            }
        }
        return segments
    }

    /// One working session. With `handAfter` set, the person does what people
    /// do when the cursor has not come: after that many seconds of looking at
    /// a display without the cursor following, they move it there by hand.
    static func run(
        desk: Desk, minutes: Double, seed: UInt64, settings: LookLeapSettings = LookLeapSettings(),
        handAfter: Double? = nil, habits: MouseHabits = MouseHabits(), observer: SimObserver? = nil
    ) -> SimResult {
        var rng = SeededRNG(seed: seed)
        // The habits draw from a generator of their own, so that a session
        // without them is, number for number, the session it always was.
        var habitRng = SeededRNG(seed: seed ^ 0x5EED_0F_4AB175)
        var result = SimResult()
        result.hours = minutes / 60
        let recorder = record(desk: desk, rng: &rng)
        observer?.calibrated(recorder)
        guard case .success(let fit) = GazeModel.train(recorder: recorder) else { return result }
        result.grade = fit.quality.grade
        result.featureSet = fit.quality.featureSet
        let layout = desk.layout
        let profile = CalibrationProfile(
            layoutSignature: layout.signature, cameraID: "sim", createdAt: Date(timeIntervalSince1970: 0),
            model: fit.model, quality: fit.quality
        )
        var engine = LookLeapEngine(settings: settings, profile: profile)
        let segments = script(desk: desk, minutes: minutes, rng: &rng)
        var user = SimUser()
        var cursor = desk.screens[0].info.frame.center
        var t = 0.0
        var index = 0
        var pending: (screen: Int, since: Double, look: Int)?
        /// When the person last took the mouse to move the cursor across.
        var handMovedAt: Double?
        /// A crossing without looking that is still to come: when, and to which display.
        var blindCrossing: (at: Double, screen: Int)?
        /// After such a crossing the hand stays on the mouse until this time.
        var blindHandUntil: Double?

        func apply(_ segment: Segment) {
            switch segment.looking {
            case .screen(let i, let u, let v):
                let a = desk.screens[i].angles(u: u, v: v)
                user.look(az: a.az, el: a.el)
            case .away(let az, let el):
                user.look(az: az, el: el)
            }
        }

        apply(segments[0])
        while index < segments.count {
            let segment = segments[index]
            if t >= segment.end {
                // The look ended without the cursor following: a miss.
                if pending != nil { pending = nil }
                index += 1
                guard index < segments.count else { break }
                let next = segments[index]
                apply(next)
                if case .screen(let i, _, _) = next.looking, !next.isGlance, next.end - next.start >= 1.0 {
                    if layout.screen(containing: cursor)?.id != desk.screens[i].info.id {
                        result.opportunities += 1
                        result.looks.append((next.start, false))
                        pending = (i, next.start, result.looks.count - 1)
                    } else if habits.blindCrossings > 0, desk.screens.count > 1, next.end - next.start >= 4.0,
                              habitRng.uniform() < habits.blindCrossings {
                        // The cursor is where the person is about to work. A
                        // little into this look the hand will take it to
                        // another display while the eyes stay here.
                        var other = habitRng.pick(desk.screens.count)
                        if other == i { other = (other + 1) % desk.screens.count }
                        blindCrossing = (next.start + habitRng.uniform(0.3, 1.0), other)
                    }
                }
                continue
            }
            user.advance(to: t, desk: desk)
            if let wait = handAfter, let p = pending, t - p.since >= wait,
               case .screen(_, var u, var v) = segment.looking {
                // The cursor has not come. The person reaches for the mouse
                // and puts the cursor where they are looking.
                if habits.aimSpread > 0 {
                    // ...or thereabouts.
                    u = min(max(u + habits.aimSpread * habitRng.normal(), 0.02), 0.98)
                    v = min(max(v + habits.aimSpread * habitRng.normal(), 0.02), 0.98)
                }
                let exact = desk.screens[p.screen].info.frame.point(u: u, v: v)
                cursor = ScreenPoint(x: exact.x.rounded(), y: exact.y.rounded())
                handMovedAt = t
                result.handMoves += 1
                pending = nil
            }
            if let blind = blindCrossing, t >= blind.at {
                blindCrossing = nil
                // Only if the cursor is still where the person works: the
                // look may have ended, or a jump may have taken it away.
                if case .screen(let i, _, _) = segment.looking, !segment.isGlance,
                   layout.screen(containing: cursor)?.id == desk.screens[i].info.id {
                    let exact = desk.screens[blind.screen].info.frame.point(
                        u: habitRng.uniform(0.1, 0.9), v: habitRng.uniform(0.1, 0.9)
                    )
                    cursor = ScreenPoint(x: exact.x.rounded(), y: exact.y.rounded())
                    blindHandUntil = t + habitRng.uniform(2.6, 4.0)
                    result.blindCrossings += 1
                }
            }
            var sample: FaceSample?
            if rng.uniform() >= desk.dropout {
                sample = FaceSample(time: t, features: user.features(desk: desk, rng: &rng))
            }
            var activity = HandActivity.idle
            if let moved = handMovedAt {
                // The hand stays on the mouse for a second, then lets go. From
                // then on the system's "seconds since the mouse moved" counts up.
                activity.secondsSinceMouseMove = max(0, t - (moved + 1.0))
            }
            if let until = blindHandUntil {
                // The same after a crossing without looking, only that the
                // hand was on the mouse for longer.
                activity.secondsSinceMouseMove = min(activity.secondsSinceMouseMove, max(0, t - until))
            }
            let out = engine.step(
                sample: sample, now: t,
                environment: EngineContext(layout: layout, cursor: cursor, activity: activity)
            )
            if out.learnedProfile != nil { result.lessons += 1; result.learnedDots += 1 }
            observer?.stepped(sample, t, EngineContext(layout: layout, cursor: cursor, activity: activity), out, engine.stats)
            if let jump = out.jump {
                cursor = jump.point
                var intended: Int?
                if case .screen(let i, _, _) = segment.looking { intended = i }
                if let i = intended, desk.screens[i].info.id == jump.screenID {
                    if segment.isGlance {
                        result.glanceJumps += 1
                    } else if let p = pending, p.screen == i {
                        result.followed += 1
                        result.looks[p.look].followed = true
                        result.latencies.append(t - p.since)
                        pending = nil
                    }
                    // Otherwise: back to the screen being worked on after a
                    // glance took the cursor away. Correct, not an opportunity.
                } else if intended != nil, !segment.isGlance, t - segment.start < 0.7 {
                    result.transitHops += 1
                } else {
                    result.strayJumps += 1
                }
            }
            t += out.nextInterval
        }
        result.stats = engine.stats
        return result
    }
}
