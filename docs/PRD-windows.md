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
- Windows 10 version 22H2 and Windows 11, 64-bit Intel/AMD. Windows on Arm is a later step.
- One download from the GitHub releases page, and `winget install` once the app is signed.

## 3. What exists on Windows today

| Product | Cost, licence | Needs | What it does | Gap LookLeap fills |
| --- | --- | --- | --- | --- |
| Tobii eye trackers with the Tobii Experience app | Hardware | A Tobii sensor | "Warp between monitors": moves the cursor to the monitor you look at. Tobii's own notes say some mouse features are disabled with more than one screen on some devices | Works with the webcam people already have |
| `bugraskl/eye-tracker` | Free, MIT | Webcam | Cursor and keyboard focus follow the display looked at | A large Python application; LookLeap is the small single-purpose version |
| `shubhendam/LookHop`, `kunalraj0316/gazehop` | Free, MIT | Webcam, Python | Same idea, created November 2026 | Early projects that need Python or carry a Python runtime |
| Keyboard shortcuts in window-manager utilities | Free | Nothing | A key press sends the cursor to another display | No key to remember |

Five open-source projects with this one idea appeared between October and December 2026. The idea
is in demand and unsettled: nobody has shipped the small, signed, native version yet.

## 4. Recommended build

### 4.1 Language and shell: C# on .NET 8, published as one self-contained file. **To prove.**

| Option | For | Against |
| --- | --- | --- |
| **C# and .NET 8, WinForms tray icon, ONNX Runtime** | First-class Windows APIs (tray, cursor, displays, camera, settings links); large contributor base; one-file publish with no runtime for the user to install; straightforward code signing | The file is tens of megabytes because it carries the .NET runtime |
| Python, MediaPipe, PyInstaller (what the existing projects do) | Fastest to prototype; MediaPipe works out of the box | Very large download, slow start, frequent antivirus false alarms on frozen Python apps; hard to keep light on battery |
| Rust with `windows-rs` and an ONNX runtime | Smallest and fastest binary | Slowest to build, smallest contributor pool, camera capture is the least mature |
| C++ with MediaPipe's own libraries | Direct access to MediaPipe | Heavy build system; the Mac project's upstream notes that the MediaPipe runtime library is deliberately avoided there |
| Swift on Windows, reusing the Mac engine as is | One engine, already tested | Immature Windows tooling for tray apps and camera; few contributors could help |

**Recommendation:** C# on .NET 8. The engine is about 1,700 lines of plain Swift with no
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

Not chosen: running Google's MediaPipe runtime itself. It is larger, and the upstream project that
Saccade forked states that it avoids that runtime on privacy grounds. That statement is theirs and
has not been checked here; shipping only model files and ONNX Runtime sidesteps the question.

### 4.3 Camera: Windows' own capture API. **To prove.**

- List cameras with friendly names, let the user choose, follow plug and unplug.
- Ask for 640 x 480 at 15 frames a second; analyse 10 a second at rest, 20 while a look is being
  confirmed, with the same still-frame skip and the same cap on processor share as the Mac build.
- Another app (a video call) may hold the camera for itself. LookLeap then rests and says "The
  camera is in use by another app". Whether opening the camera in a shared, read-only mode avoids
  this is to be tried in the first milestone.

### 4.4 Cursor and displays. **Verified in part.**

- `SetCursorPos` moves the cursor to screen coordinates (Microsoft documentation). No administrator rights.
- The app declares itself per-monitor DPI aware (version 2) in its manifest. Microsoft recommends
  setting DPI awareness in the manifest; without it, coordinates on displays with different scaling
  are wrong.
- Displays left of or above the primary one have negative coordinates; the engine already handles
  that (unit-tested).
- Follow display changes as they happen and switch to the calibration for the new arrangement.
- **To prove:** behaviour while an administrator window is in front, on the lock screen and in a
  remote-desktop session. Expected: nothing happens on the secure desktop; LookLeap rests.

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
                                   │ Turn Off        Ctrl+Alt+Win+G     │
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
| W-3 | Camera permission: detect that Windows blocks desktop apps from the camera, explain it and open the right Settings page. Windows shows no per-app prompt for desktop apps, so there is nothing to "reset"; the menu item becomes **Open Camera Settings**. | Planned. Verified: Microsoft's support page says desktop apps "cannot be individually toggled" and are controlled by "Let desktop apps access your camera". Microsoft also documents newer per-app controls that administrators can set for desktop apps; the build must handle both |
| W-4 | Start at sign-in without administrator rights. | Planned |
| W-5 | Global shortcut Ctrl+Alt+Win+G, registered only if free. Ctrl+Alt alone is avoided because it is AltGr on many keyboards. | Planned |
| W-6 | Correct on displays with different scaling (100%, 150%, 200% mixed). | Planned |
| W-7 | Rest while the PC is locked, on the secure desktop, asleep, or in a remote session. | Planned |
| W-8 | Option "also bring that window to the front". Windows restricts which app may take the foreground, so this ships after the core and may need a different mechanism than on the Mac. | Later |
| W-9 | Updates: same rules as the Mac (this repository's releases only, HTTPS, checksum, identity). A running program cannot be overwritten on Windows, so the new version is staged beside the old one and swapped at restart. Once signed, the signature is checked too. | Planned |
| W-10 | Download size under 60 MB; memory under 150 MB; processor under 5% of one core while the user sits still. | Targets, to measure |
| W-11 | The PC's battery saver halves the resting rate; option to keep the camera off on battery. | Planned |

## 7. Distribution and trust

| Channel | What the user sees | Needs |
| --- | --- | --- |
| GitHub release, unsigned | SmartScreen warning with two extra clicks | Nothing |
| GitHub release, signed | No warning once the certificate has reputation | A code-signing identity |
| `winget install lookleap` | One command | A public manifest; installers must run without user interaction and scripts are not accepted as installers (Verified: winget policies) |

Signing options, both **Verified** to exist; price and eligibility to confirm when the time comes:

- **SignPath Foundation**: free code signing for open-source projects that meet its conditions
  (an OSI-approved licence, no proprietary parts, actively maintained).
- **Azure Artifact Signing** (formerly Trusted Signing): Microsoft's paid managed signing service.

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
| SmartScreen for an unsigned app | People abandon installs at a warning | Sign before any public announcement |
| Antivirus heuristics for an app that moves the cursor and uses the camera | False alarms | No hooks, no injection, signed binary; submit to Microsoft for analysis if flagged |
| Cursor movement while an administrator window is in front | The jump may be ignored there | Test in W2; documented as a limit if so |
| Camera in use by a video call on Windows 10 | LookLeap cannot see | Rest and say so; resumes when the camera is free |
| Download size with the .NET runtime included | A large file for a small tool | Trim the published output; measure in W0 |
| Windows on Arm | Growing share of laptops | After 1.0; ONNX Runtime supports it |

## 13. Decisions needed from Rahul

1. Go-ahead to start W0.
2. Agreement on C# and .NET 8, or a preference for another stack.
3. Whether Windows waits for the Mac build's first hands-on test, so that lessons from it land in
   both. Recommended: yes, the rules should be proven on one system first.
4. Signing route and budget.

## 14. Sources

See [SOURCES.md](SOURCES.md).
