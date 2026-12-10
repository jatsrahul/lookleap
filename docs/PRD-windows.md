# LookLeap for Windows: product requirements

| | |
| --- | --- |
| Owner | Rahul Jatania |
| Document version | 1.0, 11 December 2026 |
| Product status | **Not built.** This document is the plan. Nothing in it has been tested on Windows. |
| Planned repository | `jatsrahul/lookleap-windows` (same pattern as `lidless` and `lidless-windows`) |
| Companion | [Mac requirements](PRD-macos.md), which describe a build that exists |

Every technical choice below is marked **Verified** (a cited source says so) or **To prove**
(a reasoned plan that the first milestone must confirm on a real PC).

---

## 1. Summary

The same product as on the Mac: look at another display and the cursor is already there. On
Windows it is a tray icon next to the clock, with the same menu, the same calibration, the same
rules and the same promises: everything on the PC, nothing in the cloud, light on battery, one
click to update.

Two things differ, and they drive this document:

1. **Windows has no built-in face analysis** like Apple's Vision framework. LookLeap must ship a
   small face model and something to run it.
2. **Windows treats unsigned downloads with suspicion** (SmartScreen), and its camera privacy
   switches work differently for desktop apps.

## 2. Problem, goals and non-goals

As in the [Mac requirements](PRD-macos.md), sections 2 and 3. Additional goals for Windows:

- Runs without administrator rights, installs per user.
- Windows 11, 64-bit Intel/AMD. Windows 10 left Microsoft's support on 14 October 2025, so it is
  best effort: tried on a Windows 10 machine before each release, not promised. Windows on Arm is
  a later step.
- Signed from the first public release (section 7). An unsigned Windows app is now blocked or
  labelled at three separate points: download, first run and first use of the camera.

## 3. What exists on Windows today

| Product | Cost, licence | Needs | What it does | Gap LookLeap fills |
| --- | --- | --- | --- | --- |
| **Glance Switch** | 29.99 US dollars once, closed source | Webcam | Keyboard focus and pointer follow the screen you face; tray icon; needs only the camera switch on Windows | Paid and closed; goes online for its licence key and updates |
| Eyeware Beam | 29.99 US dollars once, closed source | Webcam or phone | Gaming tracker with a "Multi-Screen Pointer" | Gaming first; paid |
| Tobii eye trackers with the Tobii Experience app | Hardware | A Tobii sensor | "Warp between monitors": moves the cursor to the monitor you look at. Tobii's own notes say some mouse features are disabled with more than one screen on some devices | Works with the webcam people already have |
| `bugraskl/eye-tracker` | Free, MIT | Webcam | Cursor and keyboard focus follow the display looked at. Its own measurements on a desktop Ryzen 7 with Windows 11: 0.55% of the whole processor on average (9% of one core), 11 ms per analysed frame, about 200 MB of memory | A large Python application; LookLeap is the small single-purpose version. Its figures are the benchmark to match on processor use and to beat on memory |
| `shubhendam/LookHop`, `kunalraj0316/gazehop` | Free, MIT | Webcam, Python | Same idea, created November 2026 | Early projects that need Python or carry a Python runtime |
| Keyboard shortcuts in window-manager utilities | Free | Nothing | A key press sends the cursor to another display | No key to remember |

Five open-source projects with this one idea appeared between October and December 2026. The idea
is in demand and unsettled: nobody has shipped the small, signed, native version yet.

## 4. Recommended build

### 4.1 Language and shell: C# on .NET 10, published as one self-contained file. **To prove.**

| Option | For | Against |
| --- | --- | --- |
| **C# and .NET 10, WinForms tray icon, ONNX Runtime** | First-class Windows APIs (tray, cursor, displays, camera, settings links); large contributor base; one-file publish with no runtime for the user to install; straightforward code signing | The file is tens of megabytes because it carries the .NET runtime |
| Python, MediaPipe, PyInstaller (what the existing projects do) | Fastest to prototype; MediaPipe works out of the box | Very large download, slow start, frequent antivirus false alarms on frozen Python apps; hard to keep light on battery |
| Rust with `windows-rs` and an ONNX runtime | Smallest and fastest binary | Slowest to build, smallest contributor pool, camera capture is the least mature |
| C++ with MediaPipe's own libraries | Direct access to MediaPipe | Heavy build system; Google's prebuilt MediaPipe runtime sends usage telemetry that cannot be switched off (section 4.2) |
| Swift on Windows, reusing the Mac engine as is | One engine, already tested | Immature Windows tooling for tray apps and camera; few contributors could help |

**Recommendation:** C# on .NET 10, the current long-term-support release (supported until
November 2028). **Verified:** .NET 8 and .NET 9 both left support on 10 November 2026, so neither
is a sound base for a new app. The engine is about 1,700 lines of plain Swift with no
operating-system calls; porting it to C# is mechanical. The two engines are kept in step by a
shared file of test cases (section 9), not by sharing code.

### 4.2 Face analysis: a face-finder and a landmark model run with ONNX Runtime. **To prove.**

| Piece | Choice | Licence | Notes |
| --- | --- | --- | --- |
| Runtime | ONNX Runtime, processor only | MIT | No graphics-card dependency; one native library |
| Find the face | BlazeFace short-range (from MediaPipe's Face Landmarker bundle) or YuNet | Apache-2.0 or MIT | 128 x 128 input. Run only when the face is lost or about once a second |
| Landmarks | MediaPipe FaceMesh V2 | Apache-2.0 | 256 x 256 input, 478 points including the irises. Verified: Google's documentation and model listing. The whole Face Landmarker bundle is 3.76 MB |
| Head direction | Fit the landmarks to a standard face shape, plus the same nose-offset measures as on the Mac | | The same six measurements feed the same engine |

Why this should be cheaper than on the Mac: the landmark model can follow the face from frame to
frame, so the costly "find the face" step runs rarely. On the Mac, Apple's Vision reports
continuous head angles only from its face-finding step, which therefore runs on every analysed
frame. (Measured on the Mac build: the landmark request on its own reports yaw in 45-degree steps
and no pitch.)

Not chosen: running Google's MediaPipe runtime itself. **Verified:** a Google maintainer confirmed
in July 2026 that the prebuilt runtime sends usage telemetry on all platforms, that there will be
no switch to turn it off, and that only a build from source leaves it out. That is incompatible
with "the only network request is the update check", so LookLeap ships the model files and runs
them with ONNX Runtime, the same decision the eye-tracker project made.

Two consequences, both **to prove** in the first milestone:

- The models are converted to ONNX during the build from Google's official bundle, pinned by
  checksum. Google does not support such conversions, so the converted model's landmarks are
  compared against reference values on the test pictures.
- Without MediaPipe's runtime there is no ready-made head-pose matrix. LookLeap fits the landmarks
  to MediaPipe's standard face shape itself with a small rigid-fit routine in C#, which avoids
  pulling in OpenCV (a large native library) for one function.

### 4.3 Camera: Windows' own capture API. **To prove.**

- Windows' own capture API (`MediaCapture` with a frame reader), which an ordinary desktop app
  can call: list cameras with friendly names, let the user choose, follow plug and unplug.
- Ask for 640 x 480 at 15 frames a second; analyse 10 a second at rest, 20 while a look is being
  confirmed, with the same still-frame skip and the same cap on processor share as the Mac build.
- Another app (a video call) may hold the camera for itself. Windows lets several apps read one
  camera but gives exclusive control to one. Plan: open the camera shared and read-only, so that
  LookLeap never blocks a call; if even that fails, rest and say "The camera is in use by another
  app". Whether Teams and Zoom start normally while LookLeap holds a shared reader is to be tried
  in the first milestone.

### 4.4 Cursor and displays. **Verified in part.**

- `SetCursorPos` moves the cursor to screen coordinates (Microsoft documentation). No administrator rights.
- The app declares itself per-monitor DPI aware (version 2) in its manifest. Microsoft recommends
  setting DPI awareness in the manifest; without it, coordinates on displays with different scaling
  are wrong.
- Displays left of or above the primary one have negative coordinates; the engine already handles
  that (unit-tested).
- Follow display changes as they happen and switch to the calibration for the new arrangement.
- After every jump LookLeap reads the cursor position back. A known quirk on displays of
  different sizes can leave the cursor at the wrong edge; setting the position a second time
  cures it.
- **To prove:** behaviour while an administrator window is in front. Reported tests say the move
  is refused while such a window has focus and works again afterwards. LookLeap never asks for
  administrator rights, so it shows "paused" in that case.
- Rest on the lock screen and the sign-in prompt (Microsoft documents that the cursor can only be
  moved on the active desktop), in a remote-desktop session, and while a full-screen game or
  presentation is in front.

### 4.5 Hand activity without hooks. **To prove.**

The Mac build reads system counters for "seconds since the mouse moved" and "seconds since a key".
Windows offers one combined counter (`GetLastInputInfo`). Plan: combine it with the cursor
position sampled at each analysed frame (a change that LookLeap did not make is a manual
movement) and the state of the mouse buttons (a drag). No keyboard or mouse hooks are installed,
so no keystroke ever reaches LookLeap and antivirus tools have nothing to object to.

## 5. Screens

### 5.1 Tray menu

```
                                   ┌────────────────────────────────────┐
                                   │ Following your eyes                │
                                   │ Calibration: excellent, 99%        │
                                   ├────────────────────────────────────┤
                                   │ Turn Off      Ctrl+Alt+Shift+F9    │
                                   │ Recalibrate…                       │
                                   ├────────────────────────────────────┤
                                   │ Camera                           ▸ │
                                   │ Speed                            ▸ │
                                   │ Near the Screen Edge             ▸ │
                                   │ Options                          ▸ │
                                   │ Permissions                      ▸ │
                                   ├────────────────────────────────────┤
                                   │ Update to 0.2.0…                   │
                                   │ About LookLeap 0.1.0               │
                                   ├────────────────────────────────────┤
                                   │ Exit                               │
                                   └────────────────────────────────────┘
                                              ▲
  ─────────────────────────────────────  ^  👁  🔊  🔋   11:42  ──────
```

The same items, in the same order, with the same wording as on the Mac. The icon has the same
three states: eye, crossed eye, eye with a warning.

### 5.2 First run

1. Windows may show "Windows protected your PC" for an unsigned download. The releases page and the
   README show the two clicks (**More info**, then **Run anyway**) until the app is signed.
2. Welcome window with the same text as on the Mac and **Calibrate Now**.
3. Calibration: identical to the Mac (five dots per display, Space, Enter, R, Esc).

### 5.3 Camera blocked

```
┌─────────────────────────────────────────────────────┐
│ Windows is not letting LookLeap use the camera      │
│                                                     │
│ Open Settings > Privacy & security > Camera and     │
│ switch on "Camera access" and "Let desktop apps     │
│ access your camera".                                │
│                                                     │
│ The camera is used only on this PC. No picture is   │
│ saved or sent anywhere.                             │
│                                                     │
│      [ Open Camera Settings ]     [ Not Now ]       │
└─────────────────────────────────────────────────────┘
```

The button opens `ms-settings:privacy-webcam` (Verified: Microsoft documents this address for the
camera privacy page). If the organisation has blocked the camera by policy, the text says so
instead, because the user cannot change it.

### 5.4 Live preview and update prompt

As on the Mac.

## 6. Requirements

Requirements S-1 to S-11 (switching), C-1 to C-6 (calibration), K-1 to K-4 (camera), P-1 to P-7
(power and memory), U-1 to U-6 (updates) and V-1 to V-5 (privacy) of the Mac document apply
unchanged, with these Windows-specific additions and differences.

| ID | Requirement | Status |
| --- | --- | --- |
| W-1 | Tray icon with the menu of 5.1; left click and right click both open it. | Planned |
| W-2 | Runs and installs without administrator rights, per user. | Planned |
| W-3 | Camera permission: detect that Windows blocks desktop apps from the camera, explain it and open the right Settings page. Today Windows shows no per-app prompt for desktop apps, so there is nothing to "reset"; the menu item becomes **Open Camera Settings**. If the organisation blocks the camera, say so instead of offering a button that cannot work. | Planned. Verified: desktop apps "cannot be individually toggled" today and are controlled by "Let desktop apps access your camera". Also verified: Windows is testing (Insider builds, September 2026) a per-app camera prompt for desktop apps in which an app whose publisher cannot be verified is labelled "Unsigned". The build must handle both, and should be signed before that reaches everyone |
| W-4 | Start at sign-in without administrator rights. | Planned |
| W-5 | Global shortcut, default Ctrl+Alt+Shift+F9, changeable, registered only if free. Microsoft reserves combinations with the Windows key for the system, and Ctrl+Alt with a letter types a character on keyboards with AltGr, so the default uses a function key. | Planned |
| W-6 | Correct on displays with different scaling (100%, 150%, 200% mixed). | Planned |
| W-7 | Rest while the PC is locked, on the secure desktop, asleep, or in a remote session. | Planned |
| W-8 | Option "also bring that window to the front". Windows restricts which app may take the foreground, so this ships after the core and may need a different mechanism than on the Mac. | Later |
| W-9 | Updates: same rules as the Mac (this repository's releases only, HTTPS, checksum, identity). A running program cannot be overwritten on Windows, so the new version is staged beside the old one and swapped at restart. Once signed, the signature is checked too. | Planned |
| W-10 | Download size under 60 MB; memory under 150 MB; processor under 5% of one core while the user sits still. | Targets, to measure |
| W-11 | The PC's battery saver halves the resting rate; option to keep the camera off on battery. | Planned |

## 7. Distribution and trust

An unsigned app meets three obstacles on Windows, all **verified** from Microsoft's own pages:
SmartScreen shows a strong block on download and first run; Smart App Control, where it is on,
blocks an unknown unsigned app outright; and the camera prompt now being tested labels it
"Unsigned". Signing is therefore part of the first public release, not a later step.

| Route | Cost | Who can use it | What the user sees | Notes |
| --- | --- | --- | --- | --- |
| **Microsoft Store, MSIX package** | Free; registration for individuals is free | Individuals worldwide | No warnings; installs and updates through the Store | Microsoft signs the package. Microsoft's own table calls this "recommended for most new apps". A packaged app gets its own camera switch and prompt, starts at sign-in through a Store mechanism, and updates through the Store instead of the in-app updater |
| **SignPath Foundation** | Free | Projects with an open-source licence, no proprietary parts and active maintenance | A warning at first, fading as the publisher gains reputation. Publisher shown as SignPath Foundation | Fits a GitHub release with the in-app updater |
| Certificate from a certificate authority | 150 to 300 US dollars a year | Anyone | As above, publisher shown as the owner | No longer gives instant trust, even at the dearest level |
| Azure Artifact Signing | About 10 US dollars a month | Individuals in the United States or Canada only; organisations in a short list of countries that does not include India | As above | Only an option if the publisher is a company registered in a listed country |
| Unsigned | Free | | Strong SmartScreen block; blocked by Smart App Control; "Unsigned" at the camera prompt | For private testing only |

**Recommendation:** two channels from the same code. The Microsoft Store for people who just want
it to work, and a GitHub release signed through SignPath Foundation for the open-source audience,
which keeps the "new version on GitHub, one click in the app" update that the Mac build has.
`winget install lookleap` can point at either; winget requires installers that run without user
interaction and does not accept scripts as installers.

## 8. Privacy and security

Identical promises to the Mac build: no frame stored or sent; one small settings file under the
user's profile; the only network request is the optional update check; no telemetry. Additional
Windows points:

- No keyboard or mouse hooks.
- No service, no driver, no administrator component.
- The model files are part of the download and are checked against fixed checksums at start.

## 9. One engine, two implementations

The decision logic must behave identically on both systems. The plan:

1. The Swift engine exports a file of cases: calibration data, a stream of measurements with
   timestamps, and the decision the engine made at each step, for each simulated desk.
2. The C# engine replays the same file in its tests and must make the same decisions.
3. Any change to the rules changes the file, and both sides must pass before a release.

This keeps the 72 engine tests and the simulated desks as the single definition of behaviour.

## 10. Testing

| Layer | What | Where |
| --- | --- | --- |
| Engine | The shared case file, plus ported unit tests | Any machine |
| Face analysis | The three face pictures from the Mac tests (head left, straight, right) through the ONNX models; yaw must follow the turn | Windows build runner |
| Cursor and displays | Move the cursor and read it back; mixed-scaling arithmetic | Windows build runner (one virtual display) |
| Camera permission | Detection logic against recorded settings states | Windows build runner |
| Install, tray, first run | Smoke test and screenshot | Windows build runner |
| Person at a camera, two and three displays, mixed scaling, laptop on battery | The same acceptance list as the Mac, section 11.1 | A real PC |

Windows build minutes cost about a sixth of Mac minutes on GitHub (0.010 against 0.062 US dollars
a minute), so the Windows project can test on every push.

## 11. Milestones

| Step | Outcome | Proves |
| --- | --- | --- |
| W0, spike | A console program: camera, ONNX models, six measurements printed live; time per frame and memory measured | Sections 4.2 and 4.3; the processor budget |
| W1, engine | C# engine passing the shared case file | Section 9 |
| W2, core app | Tray icon, calibration, cursor jump, camera picker, on/off | S, C, K requirements |
| W3, fit and finish | Power rules, permissions help, live preview, start at sign-in, shortcut | P and W requirements |
| W4, shipping | Installer, updater, release workflow, unsigned release | U requirements |
| W5, trust | Signing, winget | Section 7 |

W0 comes first because it is the only step that can invalidate the plan: if the models cannot run
within the processor budget on an ordinary laptop, section 4.2 changes.

## 12. Risks and open questions

| Risk or question | Why it matters | How it gets answered |
| --- | --- | --- |
| Head-angle quality from landmarks on Windows versus Apple's Vision on the Mac | Different measurements could need different thresholds | W0 measures the same three pictures and a live session; calibration adapts per user either way |
| Converting the MediaPipe models to ONNX | A conversion can change results | Compare against MediaPipe's own output on the test pictures in W0 |
| Unsigned builds are blocked or labelled at download, first run and first camera use | People abandon the install | Sign from the first public release: Store, SignPath Foundation, or both (section 7) |
| Windows 10 is out of support | Faults there may go unfixed | Best effort; try on a Windows 10 machine before each release |
| Antivirus heuristics for an app that moves the cursor and uses the camera | False alarms | No hooks, no injection, signed binary; submit to Microsoft for analysis if flagged |
| Cursor movement while an administrator window is in front | Reported to be refused there | Check the result of every move, show "paused", never ask for administrator rights |
| Camera in use by a video call on Windows 10 | LookLeap cannot see | Rest and say so; resumes when the camera is free |
| Download size with the .NET runtime included | A large file for a small tool | Trim the published output; measure in W0 |
| Windows on Arm | Growing share of laptops | After 1.0; ONNX Runtime supports it |

## 13. Decisions needed from Rahul

1. Go-ahead to start W0.
2. Agreement on C# and .NET 10, or a preference for another stack.
3. Whether Windows waits for the Mac build's first hands-on test, so that lessons from it land in
   both. Recommended: yes, the rules should be proven on one system first.
4. Signing route: Microsoft Store (free), SignPath Foundation (free, for the GitHub release), or both. Recommended: both.

## 14. Sources

See [SOURCES.md](SOURCES.md).
