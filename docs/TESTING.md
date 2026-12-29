# What has been tested

Last updated 29 December 2026, for version 0.3.0.

**In one line:** everything that can be checked without a person passes on macOS 15, 26 and 27 (run 12,
266 tests on each, and the end-to-end run of the real app with recorded footage). Jumping between two
real displays has been tried by a person with version 0.2; the eye features of 0.3 have not yet.

## New in 0.3.0

| What | How it is checked |
| --- | --- |
| Follow inside a screen | Rules by unit tests; in simulation every look was followed with a steady head (92% with an uneven one), landing a median of 7% of the display's width off, and it moved while the look rested 1.6 times an hour |
| Where on a display a look falls | The eyes take part only if leaving out each calibration dot in turn shows that they help |
| Nine dots always, saved by itself | Unit tests with a clock of their own; the end-to-end run makes a five-dot calibration first and checks that the panel says it is not enough |
| Scroll shortcut | Started and ended in the end-to-end run |
| Double blink | Apple's face analysis on the blink footage, then the blink detector. The end-to-end run judges it only on Macs faster than GitHub's, which need over 40 ms for a picture; an M4 needs 5 to 9 ms |

Not tested by a machine: posting scroll events, sending windows and bringing them to the front need the
Window control permission, which the build machines do not give.

The rest of this page describes the checks as they were for 0.1.1; they all still run.

## Automated checks

Each run happens on GitHub-hosted Macs (Apple silicon, virtual, one display, no camera). The raw
output of the latest run is in [`ci-results/`](../ci-results), one folder per machine.

| Run | Commit | Machine | Tests | Result |
| --- | --- | --- | ---: | --- |
| 1 | `8423306` | macOS 15.8, Xcode 16.4, Swift 6.1 | 87 | All pass. First build on a Mac; compiled without changes |
| 2 | `c7336be` | macOS 15.8 | 93 | All pass. Adds the still-frame check, the app icon and timing of each analysis step |
| 3 | `0de2848` | macOS 15.8 | 94 | All pass. Adds the cap on processor share |
| 4 | `1c48747` | macOS 15.8.3, Xcode 16.4, Swift 6.1.2 | 94 | All pass |
| 4 | `1c48747` | macOS 26.7.2, Xcode 26.6, Swift 6.3.3 | 94 | All pass |
| 4 | `1c48747` | macOS 27.0.1, Xcode 27.1, Swift 6.4 | 94 | All pass |

The engine's 72 tests also pass on Linux (Swift 6.0.3), where the engine was developed. On macOS 27
the test tool reports the two test bundles separately (22 and 72), which adds up to the same 94.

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

| Measurement | macOS 15 | macOS 26 | macOS 27 |
| --- | --- | --- | --- |
| Head yaw from Apple Vision for the three test pictures (left, straight, right) | -42.6°, 0.0°, +38.9° | the same | the same |
| Cursor: where it landed compared with where it was sent | 0 points off | 0 points off | 0 points off |
| Cursor: time for the move call | 0.18 to 0.43 ms | 0.28 ms | 1.18 ms |
| Memory eight seconds after launch, camera off | 40 MB | 60 MB | 68 MB |
| Time to analyse one frame (virtual Mac, no graphics hardware) | 57 to 86 ms | 51 to 53 ms | 42 to 45 ms |
| of which finding the face / the landmarks | 44 to 67 ms / 16 to 28 ms | 39 ms / 11 ms | 34 ms / 12 ms |
| Resting analysis rate the processor cap allows on that machine | 2.6 to 3.5 a second | 3.9 a second | 4.7 a second |
| App size (Apple silicon) | 1.4 MB | 1.4 MB | 1.4 MB |

On all three systems Vision's landmark request on its own reported the head turned 43° as exactly
-45.0° with no pitch, which is why LookLeap runs the face-finding request too.

For comparison, a third-party benchmark measured about 7.5 ms for one Vision face request on a
real M1 MacBook Air (see [SOURCES.md](SOURCES.md)). LookLeap has not been timed on a real Mac.

The release workflow has also run once: it repeated the tests, built the app for Apple silicon and
Intel together, packaged it and published release 0.1.0 (the tag `v0.1.0` exists in the
repository). Version 0.1.1, tested above, has not been released.

The launch test starts the built app, waits eight seconds, confirms it is still running and takes
a screenshot. On all three systems the screenshot shows the welcome window with the app icon and
the eye in the menu bar.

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
| Processor and battery use on a real Mac | The virtual Macs have no graphics hardware, so their 42 to 86 ms a frame says little | Run `scripts/doctor.sh`, then watch Activity Monitor for ten minutes |
| "Also Bring That Window to the Front" | Needs the Accessibility permission and real windows | Switch it on |
| Start at login, the keyboard shortcut | They need a logged-in desktop session with a person | Try them |
| Installing an update from a real release | The repository is private, so the app cannot see its releases | Becomes testable when the repository is public |
| Intel Macs; macOS 13 and 14 | GitHub retired its macOS 14 machines on 2 November 2026 and the runs used Apple silicon | Install on such a Mac |
| The new permission screens of macOS 27.3 | 27.3 was still in beta; the build machine runs 27.0 | Try "Also Bring That Window to the Front" on 27.3 |

## Running the checks yourself

```sh
swift test                 # all tests (needs full Xcode on a Mac; the engine tests also run on Linux)
scripts/build-app.sh       # builds build/LookLeap.app
scripts/doctor.sh          # self-test of the installed app: displays, cursor, vision, cameras, permissions
```

A build-and-test run on GitHub starts only when `.ci-trigger` is changed, because Mac build minutes
are charged at 0.062 US dollars each on a private repository. The file holds a run number and the
machines to use, for example `5 macos-15 macos-26 xcode-27`. So far there have been four test runs
(six machine jobs of about five minutes each) and one release run.
