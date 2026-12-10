# What has been tested

Last updated 11 December 2026, for version 0.1.0 (commit `0de2848`).

**In one line:** everything that can be checked without a person sitting in front of a camera has
been checked and passes. Nobody has yet used LookLeap at a real desk with a real camera and two or
three displays. That is the next step, and it is the one that matters most.

## Automated checks

Each run happens on a GitHub-hosted Mac (Apple silicon, macOS 15.8, Xcode 16.4, Swift 6.1.2). The
raw output of the latest run is in [`ci-results/`](../ci-results).

| Run | Commit | Tests | Result |
| --- | --- | ---: | --- |
| 1 | `8423306` | 87 | All pass. First build on a Mac; compiled without changes |
| 2 | `c7336be` | 93 | All pass. Adds the still-frame check, the app icon and timing of each analysis step |
| 3 | `0de2848` | 94 | All pass. Adds the cap on processor share |

The engine's 72 tests also pass on Linux (Swift 6.0.3), where the engine was developed.

### What the 94 tests cover

| Area | Tests | What is checked |
| --- | ---: | --- |
| Geometry | 5 | Which display a point is on, shared edges, displays left of the primary one, layout signatures |
| Smoothing | 2 | Jitter is reduced; a deliberate turn passes within 0.3 s |
| Calibration | 6 | Dot order, blink rejection, missing dots, displays that cannot be told apart, grades |
| Model | 12 | Middle, corners and edges of a display; the bezel; looking away; measurements without signal or in coarse steps are left out |
| Switching rules | 13 | Dwell, glances, bezel, blinks, look-away, mouse in use, drag, typing, cooldown, onward to a third display |
| Cursor memory | 4 | Returns to the last position per display; follows a display that moved |
| Settings and storage | 5 | Missing, unknown and bad values; damaged file; round trip |
| Engine | 5 | No calibration, another arrangement, jump and return, no face, analysis rate |
| Power policy | 4 | Camera off with one display, locked, on battery (if chosen), nobody there; on again at a keystroke |
| Update rules | 6 | Version comparison, trusted download addresses, release parsing, drafts ignored, once a day, checksum |
| Simulated desks | 10 | Thirty simulated minutes each; see below |
| Vision on real pictures | 6 | One face found in each of three pictures; an empty frame has none; nose offset and Vision's yaw both follow the head turn; calibrate and classify from pictures; time per frame |
| Vision cost | 1 | Records where the time of one frame goes |
| Still-frame check | 4 | The same scene is not analysed twice; a head turn or a small shift is; an old reference is not trusted |
| Displays and cursor | 4 | Reads the arrangement; moves the real cursor and reads it back; coordinate conversion; hand-activity counters |
| Platform and updater | 7 | Settings links, permission and power state, checksum, update identity, self-test, sample picture, processor cap |

### Measurements from the Mac runs

| Measurement | Value |
| --- | --- |
| Head yaw reported by Apple Vision for the three test pictures (turned left, straight, turned right) | -42.6°, 0.0°, +38.9° |
| Nose-offset measure for the same pictures | -0.217, +0.007, +0.226 |
| Cursor: where it landed compared with where it was sent | 0 points off, every time |
| Cursor: time for the move call | 0.18 to 0.43 ms |
| App size (Apple silicon) | 1.4 MB |
| Memory eight seconds after launch, camera off | 40 MB |
| Time to analyse one frame on the virtual Mac (no graphics hardware) | 57 to 86 ms: about 45 to 67 ms to find the face, 16 to 28 ms for the landmarks |
| Resting analysis rate the cap allows on that virtual Mac | 3.5 a second |
| Vision's landmark request on its own, for the head turned 43° | yaw -45.0° exactly, no pitch (which is why LookLeap runs the face-finding request too) |

The release workflow has also run once: it repeated the tests, built the app for Apple silicon and
Intel together, packaged it and published release 0.1.0 (the tag `v0.1.0` exists in the
repository).

The launch test starts the built app, waits eight seconds, confirms it is still running and takes
a screenshot. The screenshot shows the welcome window with the app icon and the eye in the menu
bar.

### Simulated desks

A model of a person at a desk produces the six measurements with noise, drop-outs, slow changes
of posture, short glances and looks at a phone. The engine calibrates on it and then runs for
thirty simulated minutes at the default "Fast" setting.

| Desk | Looks followed | Stray jumps per hour | Median delay | 95th percentile |
| --- | ---: | ---: | ---: | ---: |
| Two displays side by side | 127 of 128 | 0 | 0.39 s | 0.65 s |
| Three displays | 126 of 129 | 0 | 0.44 s | 0.79 s |
| Laptop below an external display | 129 of 129 | 0 | 0.44 s | 0.67 s |
| Camera well off-centre | 129 of 129 | 0 | 0.39 s | 0.60 s |
| One frame in five lost | 129 of 130 | 0 | 0.43 s | 0.78 s |
| Eyes unreadable | 127 of 128 | 0 | 0.39 s | 0.65 s |
| A person who moves mostly their eyes | 123 of 128 | 0 | 0.41 s | 1.11 s |
| Head angles arriving in coarse steps (degraded mode) | 126 of 129 | 12 | 0.45 s | 0.97 s |
| "Relaxed" setting, two displays | 125 of 127 | 0 | 0.77 s | 1.04 s |

By setting, over three runs of thirty minutes on each of three desks: Instant has a median of
0.30 to 0.35 s with 2 to 3 stray jumps an hour; Fast 0.40 to 0.43 s with none; Balanced 0.53 to
0.58 s; Relaxed 0.77 to 0.82 s.

These are simulations with assumed noise. They show the rules behave and they catch regressions.
They are not a measurement of accuracy on a real face.

## Not tested

| What | Why not | How to test |
| --- | --- | --- |
| A real person at a real camera | The build machines have no camera and no person | Section 11.1 of the Mac requirements |
| Two and three real displays | The build machines have one virtual display | The same list |
| The calibration screens | They need a person and several displays | Calibrate once and watch |
| Camera choice, unplugging, iPhone as camera | No camera on the build machines | Try each in the Camera menu |
| The camera permission prompt and its repair | The prompt needs a person to answer it | Refuse once, then use Permissions in the menu |
| Processor and battery use on a real Mac | The virtual Mac has no graphics hardware, so its 57 to 86 ms a frame says little | Run `scripts/doctor.sh`, then watch Activity Monitor for ten minutes |
| "Also Bring That Window to the Front" | Needs the Accessibility permission and real windows | Switch it on |
| Start at login, the keyboard shortcut | They need a logged-in desktop session with a person | Try them |
| Installing an update from a real release | The repository is private, so the app cannot see its releases | Becomes testable when the repository is public |
| Intel Macs, macOS 13 and 14, macOS 26 | The runs used Apple silicon on macOS 15 | Install on such a Mac |

## Running the checks yourself

```sh
swift test                 # all tests (needs full Xcode on a Mac; the engine tests also run on Linux)
scripts/build-app.sh       # builds build/LookLeap.app
scripts/doctor.sh          # self-test of the installed app: displays, cursor, vision, cameras, permissions
```

A build-and-test run on GitHub starts only when the number in `.ci-trigger` is changed, because Mac
build minutes are charged at 0.062 US dollars each on a private repository. The three runs so far
took about five minutes each.
