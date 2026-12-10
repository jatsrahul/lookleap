# LookLeap for Mac: product requirements

| | |
| --- | --- |
| Owner | Rahul Jatania |
| Document version | 1.0, 11 December 2026 |
| Product status | First test build: 0.1.0 is released, 0.1.1 is on the main branch. Built and automatically tested on macOS 15, 26 and 27; not yet tried by a person at a real camera. |
| Repository | `jatsrahul/lookleap` (private) |
| Companion | [Windows requirements](PRD-windows.md) |

Each requirement below carries a status: **Built** (in 0.1.0 and covered by an automated test),
**Built, untested by hand** (in 0.1.0, but only a person at a real desk can confirm it), or **Planned**.

---

## 1. Summary

People with two or three displays lose time and attention dragging the cursor from one display to
another, and then hunting for it. LookLeap removes the trip. It is a menu-bar app that watches,
through a camera the user picks, which display the user is facing. When they look at another
display for a fifth of a second, the cursor is put on that display, at the spot where they last
left it there.

It runs entirely on the user's Mac. No picture is stored or sent, there is no account and no
server. It is free and open source, installs from a GitHub repository, and updates itself from
GitHub releases with one click.

## 2. The problem

- With two or three displays, the cursor is usually on the display the user was working on a moment
  ago, not the one they are looking at now. Every switch costs a sweep of the mouse or a couple of
  flicks on the trackpad, plus a moment to find the pointer.
- The user's own words: "I have two screens, at times three screens, and I have to physically move my
  mouse cursor to a different screen to start working on it."
- People have asked for exactly this for years:
  - "Is there any software for Mac which watches out head and focus a window that is in a specified
    monitor based on our head angle? I'm using 3 monitors at the same time and hitting cmd + tab is
    always the pain." (Ask Different, 2014)
  - "In a setup with 3 or more monitors, it can take a long time to move the mouse between
    monitors. Additionally, sometimes the mouse pointer can be lost and hard to find again."
    (Microsoft PowerToys issue 984, 2019)
  - "Constantly moving the mouse cursor between the large external monitor and the laptop screen is
    fatiguing." (the same issue, 2022)
- Until 2026 the answers were keyboard shortcuts that jump the cursor between displays (the user
  has to remember and press them), dedicated eye-tracking hardware, or head-mouse accessibility
  tools that steer the pointer continuously. In 2026 webcam products for this appeared, paid and
  free. See section 4.

## 3. Goals and non-goals

**Goals**

1. Looking at another display moves the cursor there, with no other action.
2. It feels immediate: the cursor is there by the time the user reaches for the mouse.
3. It never fights the user. When unsure, it does nothing.
4. Private by construction: on-device only.
5. Light enough to leave on all day: small memory, little battery, camera off when it cannot help.
6. Installable by one command from GitHub; updates in one click; permissions explained and repairable.
7. Controls where the user expects them: a menu-bar icon with on/off, camera choice and status.

**Non-goals for version 1**

- Steering the pointer with the eyes within a display (pixel-level gaze). A webcam cannot do this
  reliably; see section 9.
- Clicking, scrolling or typing by gaze.
- Switching between windows or split panes on the same display.
- Recognising who the user is, or anything else about the face.
- Any analytics, account or cloud feature.

## 4. What exists today

| Product | Platforms | Cost, licence | Needs | What it does | Why it is not the answer |
| --- | --- | --- | --- | --- | --- |
| **Glance Switch** | Mac, Windows | 29.99 US dollars once (list 49.99), closed source | Any webcam | Moves keyboard focus to the screen, window or split pane you face and brings the pointer along; eye icon in the menu bar or tray; 300 ms wait, nine calibration spots per screen, learns from clicks | The polished paid product, and almost certainly the kind of thing this project was inspired by. Closed, paid, and goes online for its licence key and updates |
| Eyeware Beam | Windows, Mac, Linux | 29.99 US dollars once, closed source | Webcam or phone | A gaming head and eye tracker that also has a "Multi-Screen Pointer" | Gaming first; paid |
| `jnsahaj/gazectl` | Mac | Free, MIT, 134 stars | Any webcam | Command-line tool: Apple Vision head angle, two seconds of calibration per monitor, moves the cursor and clicks to take focus | A terminal tool; clicks on your behalf; idle since March 2026 |
| Keyboard shortcuts in window managers and cursor utilities | Mac | Free to paid | Nothing | A key press sends the cursor to the next display | The user must remember and press a key each time |
| macOS Head Pointer (Accessibility) | Mac | Built in | Any camera | Head movement steers the pointer continuously | Built for hands-free control, not for display switching; constant motion |
| Tobii eye trackers with "warp between monitors" | Windows | Hardware purchase | A Tobii sensor | Moves the cursor to the monitor you look at | Extra hardware; Windows only |
| `bugraskl/eye-tracker` | Windows, Mac, Linux | Free, MIT | Any webcam | Cursor and keyboard focus follow the display looked at; many extras. Its own figures on a desktop PC: 9% of one processor core on average, about 200 MB of memory | A large Python and Qt application. Good prior art; LookLeap borrows its switching rules and aims for a fraction of its memory |
| Saccade (Rahul's private fork of the above, October 2026) | Windows, Mac, Linux | Private | Any webcam | As above, plus window and pane focus | Never released; its last build run on 23 October failed on every job within three seconds |
| Small recent projects (`shubhendam/LookHop`, two called `gazehop`, a prototype called `glancehop`), all created in November and December 2026 | Windows first, some Mac | Free, mostly MIT | Any webcam | Same idea | Python projects, 0 to 3 stars each; none is a native Mac menu-bar app |

So the idea is proven and the market is crowded. LookLeap cannot win by existing; it has to win
on being free, open, native, tiny and trustworthy: no licence server, no click on the user's
behalf, permissions that survive updates, and tests anyone can run. Its place among these: the
smallest thing that does the one job well. A native app of about
1.4 MB that uses the face analysis already built into macOS, so there is no model to download and no
Python runtime, with the camera off whenever it cannot help.

Sources for this table are listed in section 17.

## 5. Principles

1. **When in doubt, do nothing.** A missed jump costs the user one mouse movement. A wrong jump costs trust.
2. **The hand always wins.** Any mouse movement postpones a jump; a drag forbids it.
3. **Nothing leaves the Mac.** The only network request is the optional update check.
4. **Ask for the least.** Camera only. Accessibility only if the user switches on the one option that needs it.
5. **Say what is happening.** The first line of the menu always states the current state in plain words.
6. **Cost nothing when idle.** One display, locked screen, empty chair: camera off.

## 6. Who it is for

- **Primary: the multi-display knowledge worker** (Rahul): a laptop plus one or two external displays,
  switching displays tens of times an hour.
- **Secondary:** traders, developers, video editors and support agents with three or more displays.
- **Not the target:** people who need hands-free pointer control. macOS Head Pointer serves them.

## 7. User journeys and screens

### 7.1 Install

```
$ git clone https://github.com/jatsrahul/lookleap.git
$ cd lookleap && ./install.sh
==> Building LookLeap 0.1.0 (about a minute the first time)
==> Installing to /Applications
==> Starting LookLeap
LookLeap is running: look for the eye icon at the right of the menu bar.
```

Once the repository is public, a one-line installer that downloads the built app is planned
(section 12).

### 7.2 Welcome (first launch)

```
┌──────────────────────────────────────────────┐
│                  [app icon]                  │
│             Welcome to LookLeap              │
│                                              │
│  Look at another display and your cursor     │
│  is already there.                           │
│                                              │
│  LookLeap lives in the menu bar (the eye     │
│  icon). It watches through your camera,      │
│  entirely on this Mac: no picture is saved   │
│  or sent anywhere.                           │
│                                              │
│  First it needs about ten seconds per        │
│  display to learn where your screens are.    │
│                                              │
│        [ Calibrate Now ]   [ Later ]         │
└──────────────────────────────────────────────┘
```

With one display connected the only button is **OK**, and LookLeap rests until a second display appears.

### 7.3 Camera permission

The system prompt appears the first time the camera is needed, with this explanation:

> LookLeap looks at which way your head and eyes are turned to work out which display you are
> looking at. Pictures are analysed on this Mac and thrown away at once. Nothing is saved or sent
> anywhere.

If the answer is no, or was no earlier:

```
┌──────────────────────────────────────────────┐
│ LookLeap is not allowed to use the camera    │
│                                              │
│ Open System Settings, go to Privacy &        │
│ Security > Camera and switch LookLeap on.    │
│ If LookLeap is not in the list, choose       │
│ Permissions > Reset and Ask Again from its   │
│ menu.                                        │
│                                              │
│ The camera is used only on this Mac. No      │
│ picture is saved or sent anywhere.           │
│                                              │
│   [ Open Camera Settings ]   [ Not Now ]     │
└──────────────────────────────────────────────┘
```

### 7.4 Calibration

Every display dims. The first display shows the instructions; the others wait.

```
┌────────────────────────── display 1 ──────────────────────────┐
│                                                               │
│                 Teach LookLeap your screens                   │
│                                                               │
│   Sit the way you normally work. A dot will appear on each    │
│   display in turn. Look at each dot the way you naturally     │
│   would: turn your head as much as you usually do, no more    │
│   and no less.                                                │
│                                                               │
│   It takes about ten seconds per display.                     │
│                                                               │
│   Press Space to start.  Esc cancels.                         │
└───────────────────────────────────────────────────────────────┘
```

Then five dots per display, centre first, then the four corners:

```
┌────────────────────────── display 1 ──────────────────────────┐   ┌──────── display 2 ────────┐
│      ◯                                                        │   │                           │
│    ( ● )   ring closes in while the eyes settle (0.9 s),      │   │   Look at the dot on      │
│      ◯     then an arc fills while frames are taken (1.3 s)   │   │   Built-in Retina Display │
│                                                               │   │                           │
│  Dot 2 of 10  ·  Esc cancels                                  │   │                           │
└───────────────────────────────────────────────────────────────┘   └───────────────────────────┘
```

If the face is lost: "Can't see your face. Check the camera and the light." The dot waits, and is
repeated up to twice before calibration stops with advice.

Result:

```
┌───────────────────────────────────────────────────────────────┐
│               Calibration: Excellent (99%)                    │
│                                                               │
│               Built-in Retina Display: 100%                   │
│               DELL U2723QE: 98%                               │
│                                                               │
│        The screens are easy to tell apart.                    │
│                                                               │
│   Press Return to save.  R to try again.  Esc to cancel.      │
└───────────────────────────────────────────────────────────────┘
```

The percentage is honest: each dot is predicted by a model that was fitted without that dot.
Grades: Excellent from 97%, Good from 90%, Fair from 75%, Poor below.

### 7.5 The menu

```
  👁                                            (menu-bar icon: eye / crossed eye / eye with warning)
┌───────────────────────────────────────────────┐
│ Following your eyes                           │  ← always says the current state
│ Calibration: excellent, 99%                   │
├───────────────────────────────────────────────┤
│ Turn Off   ⌃⌥⌘G                               │
│ Recalibrate…                                  │
├───────────────────────────────────────────────┤
│ Camera                                      ▸ │  System Default ✓ · FaceTime HD Camera (in use) ·
│                                               │  Logitech Brio · iPhone Camera · Live Preview…
│ Speed                                       ▸ │  Instant 0.1 s · Fast 0.2 s ✓ · Balanced 0.35 s · Relaxed 0.6 s
│ Near the Screen Edge                        ▸ │  Eager · Normal ✓ · Careful
│ Options                                     ▸ │  see 8.6
│ Permissions                                 ▸ │  Camera: allowed ✓ · Window control: not needed ·
│                                               │  Reset and Ask Again…
├───────────────────────────────────────────────┤
│ Update to 0.2.0…                              │  ← only when a newer release exists
│ About LookLeap 0.1.0                          │
├───────────────────────────────────────────────┤
│ Quit LookLeap   ⌘Q                            │
└───────────────────────────────────────────────┘
```

Status lines, one of which is always shown:

| State | Line | Icon |
| --- | --- | --- |
| Working | Following your eyes | eye |
| Camera sees no face | Looking for your face… | eye |
| Face turned away | You are looking away from the screens | eye |
| Switched off | Off | crossed eye |
| One display | Resting: one display connected (camera off) | crossed eye |
| Nobody for a minute | Resting: nobody in view (camera off) | crossed eye |
| Locked or asleep | Paused while the screen is locked | crossed eye |
| On battery, if chosen | Paused on battery (camera off) | crossed eye |
| No calibration for this desk | Needs calibration for these displays | eye with warning |
| Camera refused | Needs permission to use the camera | eye with warning |
| No camera | No camera found | eye with warning |

### 7.6 A jump

Nothing appears except the cursor in its new place and, for a third of a second, a ring closing in
on it so the eye finds it. The ring can be switched off.

### 7.7 Live preview

```
┌──────────── LookLeap Live Preview ────────────┐
│ ┌───────────────────────────────────────────┐ │
│ │                                           │ │
│ │             (camera picture)              │ │
│ │                                           │ │
│ └───────────────────────────────────────────┘ │
│ Camera: FaceTime HD Camera   10 readings/s    │
│ Frames analysed: 412   answered without       │
│   analysis (nothing moved): 1,380             │
│ Face: yes   head yaw -18°  pitch +4°          │
│ nose -0.12 -0.66   eyes -0.03 +0.05           │
│ Looking at: DELL U2723QE (distance 0.4,       │
│   next nearest +7.2)                          │
│ Calibration: excellent, 99%, using head       │
│ Status: Following your eyes  [alreadyThere]   │
│ Jumps since start: 37                         │
└───────────────────────────────────────────────┘
```

For checking the camera angle and for troubleshooting. Nothing in it is recorded.

### 7.8 Update

```
┌──────────────────────────────────────────────┐
│ Update LookLeap to 0.2.0?                    │
│                                              │
│ (release notes)                              │
│                                              │
│ LookLeap will download the new version from  │
│ GitHub, check it, replace itself and         │
│ restart. Your settings and calibration are   │
│ kept.                                        │
│                                              │
│   [ Update and Restart ]    [ Not Now ]      │
└──────────────────────────────────────────────┘
```

### 7.9 Permission repair

```
┌──────────────────────────────────────────────┐
│ Reset LookLeap's permissions?                │
│                                              │
│ macOS will forget its Camera and             │
│ Accessibility answers for LookLeap and ask   │
│ you again. Nothing else is changed.          │
│                                              │
│   [ Reset and Ask Again ]    [ Cancel ]      │
└──────────────────────────────────────────────┘
```

## 8. Requirements

### 8.1 Switching

| ID | Requirement | Acceptance | Status |
| --- | --- | --- | --- |
| S-1 | When the user looks at a display other than the cursor's for the dwell time, the cursor moves to that display. | In simulated 30-minute sessions on four desk layouts at least 97% of deliberate looks are followed (95% with three displays). On a real desk: 19 of 20 deliberate looks. | Built, untested by hand |
| S-2 | The cursor lands where it last was on that display, or in the middle the first time. Option: always the middle. | Unit tests; position survives a rearrangement of displays. | Built |
| S-3 | Dwell is selectable: 0.1, 0.2 (default), 0.35 or 0.6 s. | Setting changes the measured delay. | Built |
| S-4 | A glance shorter than the dwell does nothing. | 0 jumps on 60 to 120 ms glances in simulation. | Built |
| S-5 | Looking at the border between two displays does nothing. Selectable: Eager, Normal, Careful. | Unit test: frames at the seam never support a jump. | Built |
| S-6 | Looking away from every display (phone, desk, door) does nothing. Can be switched off. | At most 2 stray jumps an hour in simulation; target 0 on a real desk in an hour of normal work. | Built, untested by hand |
| S-7 | No jump while the mouse moved in the last second, and never during a drag. The jump happens when the hand lets go, if the user is still looking. | Unit tests. | Built |
| S-8 | No jump back to the display just left for 0.6 s. Carrying on to a third display is not delayed. | Unit tests. | Built |
| S-9 | A blink or one unreadable frame does not restart the dwell (0.25 s tolerance). | Unit test. | Built |
| S-10 | With more than one face in view, the largest face is the user. | Code path; untested with two real people. | Built, untested by hand |
| S-11 | Option, off by default: also bring the window under the cursor to the front. No click is sent. While this is on, no jump within 2 s of typing. | Needs the window-control permission (section 8.7), which macOS 27.3 makes harder to grant. | Built, untested by hand |

### 8.2 Calibration

| ID | Requirement | Status |
| --- | --- | --- |
| C-1 | Five dots per display, about ten seconds per display, keyboard-driven (Space, Return, R, Esc). | Built, untested by hand |
| C-2 | One calibration per arrangement of displays and per camera, chosen automatically when either changes. | Built |
| C-3 | An honest grade, per display, measured on dots the model was not fitted to. | Built |
| C-4 | Calibration fails with plain advice when the face is not visible or the displays cannot be told apart. | Built |
| C-5 | Calibration picks the measurements that work for this user and camera, and leaves out any that are noisy or come in coarse steps. | Built |
| C-6 | Refine the calibration over time from where the user actually moves the mouse. | Planned |

### 8.3 Camera

| ID | Requirement | Status |
| --- | --- | --- |
| K-1 | List built-in, USB and iPhone cameras; choose one or follow the system default. | Built, untested by hand |
| K-2 | If the chosen camera disappears, fall back to the default and say so; pick it up again when it returns. | Built, untested by hand |
| K-3 | Live preview with the numbers LookLeap derives. | Built, untested by hand |
| K-4 | Ask the camera for a small picture and 15 frames a second where it offers them. | Built |

### 8.4 Power and memory

| ID | Requirement | Target | Status |
| --- | --- | --- | --- |
| P-1 | Camera off with one display, when locked or asleep, when switched off, with no calibration, and after a minute with nobody in view. Back on at the next keystroke or mouse move. | Camera light off in each case | Built; policy unit-tested; untested by hand |
| P-2 | Analyse about 10 frames a second while the user rests on one display, 20 only while a look is being confirmed, 3 when nobody is in view. Half the resting rate in Low Power Mode. | | Built |
| P-2a | Face analysis never takes more than a fifth of one processor core at rest, or half while a look is being confirmed. On a slow Mac LookLeap analyses fewer frames instead of using more power. | Rule unit-tested | Built |
| P-3 | Do not analyse a frame in which nothing moved; reuse the last answer for up to one second. Never during calibration or while a look is being confirmed. | Most frames skipped while reading or typing | Built; gate unit-tested on still images; saving unmeasured on a real camera |
| P-4 | Option: camera off on battery. | | Built |
| P-5 | Memory in use. | Under 100 MB while watching. Measured so far, just after launch with the camera off: 40 MB on macOS 15, 60 MB on macOS 26, 68 MB on macOS 27. | To measure on a real Mac |
| P-6 | Processor use while watching a person who sits still. | Under 5% of one core. One analysis took 42 to 86 ms on GitHub's virtual Macs, which have no graphics hardware. A third-party benchmark measured about 7.5 ms for one Vision face request on an M1 MacBook Air, which suggests a real Mac is several times faster; LookLeap itself has not been measured on one. `scripts/doctor.sh` reports the figure for the Mac it runs on. | To measure on a real Mac |
| P-7 | App size. | Under 5 MB. Measured: 1.4 MB. | Built |

### 8.5 Speed

"Instant" has four parts, and only the last is the computer:

| Step | Time | Basis |
| --- | --- | --- |
| The head follows the eyes across the border between displays | 0.10 to 0.20 s | Human; modelled |
| Wait for the next analysed frame | 0 to 0.10 s | 10 frames a second at rest |
| The look has to last | 0.20 s (0.10 s on Instant) | Setting |
| Analyse the frame and move the cursor | Cursor call measured at 0.0002 to 0.0012 s; analysis measured at 0.04 to 0.09 s on virtual Macs without graphics hardware, to be measured on a real one | Automated runs |
| **Total, look to cursor** | **about 0.4 s on Fast, 0.3 s on Instant (median, simulated)** | Simulation |

The requirement is that the cursor has arrived by the time the hand is on the mouse. A dwell
shorter than 0.1 s would make every passing glance move the cursor: in simulation the 0.1 s setting
already produces two to three stray jumps an hour where 0.2 s produces none.

### 8.6 Options

Return to where the cursor was (default) or always land in the middle · show a ring where the
cursor lands · ignore looks away from the screens · also bring that window to the front · keep the
camera off on battery · the shortcut ⌃⌥⌘G · start at login · check for updates automatically.
All **Built**; start at login and the shortcut are untested by hand.

### 8.7 Permissions

| Permission | Needed for | Asked | If missing |
| --- | --- | --- | --- |
| Camera | Everything | At first calibration | Status line, warning icon, a dialog with a button that opens the right Settings page |
| Window control | Only option S-11 | When that option is switched on | The option does nothing; the menu offers to open Settings |
| Input Monitoring, Screen Recording | Never requested | | |

"Window control" is LookLeap's own name for the permission that lets one app act on another's
windows, because Apple's name for it is changing. Up to macOS 26 it is **Accessibility**. macOS 27
lists it as **Device Control and Data Access**, and macOS 27.3 (in beta on 16 November 2026) splits
that into **Accessibility**, for assistive apps, and **System & App Protection Override**, where
the user picks the apps that may be controlled, can be asked every time, and sees an indicator
while it happens. LookLeap's core never needs it. Option S-11 does, which is one more reason it is
off by default; whether it stays worth offering on macOS 27.3 is an open question (section 14).

Moving the cursor needs no permission. Knowing how recently the mouse or keyboard was used comes
from system counters that need no permission and reveal no content.

| ID | Requirement | Status |
| --- | --- | --- |
| R-1 | The menu shows each permission's state at all times. | Built |
| R-2 | One action opens the correct page of System Settings. Because Apple has moved these pages more than once, LookLeap tries the current address, then the older one, then the Privacy & Security page itself. | Built, untested by hand |
| R-3 | "Reset and Ask Again" clears LookLeap's entries so that macOS asks afresh. This is the cure when a permission is shown as allowed but does not work. Apple documents the cause: macOS remembers a permission against the app's signing identity, and for an app signed "ad hoc" (no certificate) that identity is tied to one exact version, so every update looks like a different app. | Built, untested by hand |
| R-4 | Sign releases with one stable certificate so that permissions survive updates. A self-signed certificate kept as a secret of the repository is enough for this and costs nothing; it does not remove the Gatekeeper warning, which only Apple's Developer ID does. | Planned; needs a secret added to the repository |

### 8.8 Updates

| ID | Requirement | Status |
| --- | --- | --- |
| U-1 | Once a day, and on request, ask GitHub for the newest release. The request carries no identifier. Can be switched off. | Built; parsing and rules unit-tested; untested against a real release |
| U-2 | When a newer version exists, the menu shows "Update to x.y.z…". | Built |
| U-3 | One click downloads, verifies and installs it, then restarts. Settings and calibration are kept. | Built, untested end to end |
| U-4 | A download is accepted only from this repository's release downloads over HTTPS; its SHA-256 must match the published checksum; it must be LookLeap at the claimed version; its signature must be intact. Otherwise nothing is installed. | Built; address, checksum and identity rules unit-tested |
| U-5 | A release is produced by raising the number in `VERSION` and changing `.release-trigger`. | Built. Run once: release 0.1.0 was published on 11 December 2026 |
| U-6 | Updates work for other people only when the repository is public. | Needs Rahul's decision |

### 8.9 Privacy and security

| ID | Requirement | Status |
| --- | --- | --- |
| V-1 | No frame is written to disk or sent anywhere. Frames are analysed in memory and dropped. | Built |
| V-2 | The only file is `~/Library/Application Support/LookLeap/state.json`: settings and calibration numbers. | Built |
| V-3 | The only network use is U-1 and U-3. With update checks off there is none. | Built |
| V-4 | No telemetry, analytics or crash upload. | Built |
| V-5 | The updater cannot be pointed at another address by the release data. | Built, unit-tested |

Known limit: without a paid Apple certificate the app is signed "ad hoc". The checksum protects
against a damaged or swapped download, not against someone who controls the GitHub account. A
Developer ID signature and notarisation close that gap (section 12).

## 9. How it decides

**What a webcam can and cannot tell.** Head direction is the steady signal. Where the eyes point
inside the head is much noisier from a webcam. Two displays side by side put their centres 40 to
50 degrees apart as seen from the chair, which is far more than the error of a head-direction
estimate, so telling displays apart is comfortably possible. Telling which word the user is
reading is not.

**Measurements.** For each analysed frame Apple's Vision framework reports the head's yaw and
pitch and the outline of the eyes, pupils and nose. Two requests are needed: the face-finding
request (revision 3) is the one that reports continuous angles. Measured on a real Mac: the
landmark request on its own reported yaw as -45° for a head turned 43°, and no pitch at all. LookLeap keeps six numbers: yaw, pitch, the
nose's offset from the midpoint between the eyes (two numbers, a second and independent measure of
head turn), and the pupils' position inside the eye openings (two numbers).

**Calibration.** While the user looks at five dots on a display, each number changes in roughly a
straight line across the display. So each display becomes a flat patch in "measurement space",
fitted to its own dots only. Nothing is assumed about where the camera sits or how the displays
are arranged. Each number is weighted by how steady it was while the user held still.

**Choosing the measurements.** Several subsets of the six numbers are tried. Each is graded by
leaving one dot out, fitting to the rest and classifying the frames of the dot that was left out.
The default is the four head measurements; the eyes are added only when they clearly improve the
separation. A measurement that is constant on most dots but differs between dots is coming in
coarse steps and is left out.

**Deciding.** For each frame: the distance to every display's patch, in units of measurement
noise. A frame supports a jump only if it lies on or very near a display, that display is not the
cursor's, and it is nearer than the runner-up by a clear margin. Support has to persist for the
dwell time. Then the rules of section 8.1 apply.

**Evidence so far.**

| Simulated desk, 30 minutes, Fast | Looks followed | Stray jumps per hour | Median delay | 95th percentile |
| --- | ---: | ---: | ---: | ---: |
| Two displays side by side | 127 of 128 | 0 | 0.39 s | 0.65 s |
| Three displays | 126 of 129 | 0 | 0.44 s | 0.79 s |
| Laptop below an external display | 129 of 129 | 0 | 0.44 s | 0.67 s |
| Camera well off-centre | 129 of 129 | 0 | 0.39 s | 0.60 s |
| One frame in five lost | 129 of 130 | 0 | 0.43 s | 0.78 s |
| Eyes unreadable (glasses glare) | 127 of 128 | 0 | 0.39 s | 0.65 s |
| A person who moves mostly their eyes | 123 of 128 | 0 | 0.41 s | 1.11 s |

These are simulations of a person, with assumed noise. They show that the rules behave and they
guard against regressions. They do not prove accuracy on a real face. On a real Mac, Vision
measured the three test pictures (head turned left, straight, right) at yaw -43°, 0° and +39°,
which confirms the signal is continuous and has the expected size.

## 10. Architecture

```
camera frame ─▶ still-frame gate ─▶ Vision face analysis ─▶ six numbers ─┐
                (nothing moved?         (LookLeapMac)                    │
                 reuse last answer)                                      ▼
                                              smoothing ─▶ nearest display ─▶ switching rules ─▶ jump
                                                         (LookLeapCore: plain Swift, no Apple-only code)
                                                                                                  │
display arrangement, cursor position, hand activity ─────────────────────────────────────────────┘
```

- `LookLeapCore` (about 1,700 lines): geometry, smoothing, calibration, the model, switching
  rules, cursor memory, settings, power policy, update rules. No operating-system calls, so its
  tests run anywhere.
- `LookLeapMac` (about 2,200 lines): camera, Vision, cursor, displays, permissions, menu,
  calibration screens, live preview, updater, self-test.
- `LookLeap`: a 25-line entry point.
- No third-party code. No model files.

## 11. Testing

| Layer | What | Where | Result |
| --- | --- | --- | --- |
| Engine | 72 unit tests and simulated desks | Linux; macOS 15, 26 and 27 | Pass |
| Vision | Three face pictures and an empty frame through the real Vision framework; calibrate and classify from pictures | macOS 15, 26 and 27 build machines | Pass, identical angles on all three |
| Display and cursor | Read the arrangement; move the real cursor and read it back | macOS 15, 26 and 27 build machines | Pass, 0 points off |
| Updater | Checksum, bundle identity, download address rules | macOS 15, 26 and 27 build machines | Pass |
| App | Build, sign, `--selftest`, launch and stay up, screenshot | macOS 15, 26 and 27 build machines | Pass |
| **Person at a camera, two and three displays** | Section 11.1 | Rahul's Mac | **Not done** |

The automated record is in [TESTING.md](TESTING.md).

### 11.1 Acceptance on a real desk

1. Install with `./install.sh`. The eye appears in the menu bar.
2. Calibrate. Grade is Good or Excellent.
3. Look at each display in turn, 20 times. At least 19 jumps arrive, within about half a second.
4. Work normally for an hour with the phone on the desk. Count jumps nobody asked for. Target: none.
5. Drag a window while looking at another display. The cursor must not jump.
6. Unplug a display. Status reads "Resting: one display connected" and the camera light goes out.
7. Lock the screen. The camera light goes out. Unlock: it resumes.
8. Leave the desk for two minutes. The camera light goes out. Touch the mouse: it resumes.
9. Switch the camera permission off in System Settings. LookLeap says so and offers the fix.
10. In Activity Monitor: memory under 100 MB, processor under 5% while reading.

## 12. Distribution

| Stage | How people install | Status |
| --- | --- | --- |
| Now, private repository | `git clone` and `./install.sh` builds on the user's Mac. No Gatekeeper warning, because nothing is downloaded as an app. | Built |
| Public repository | A one-line installer fetches the release archive; in-app updates work for everyone. | Needs the repository made public |
| Stable identity (free) | Releases signed with one self-signed certificate: permissions survive updates. Gatekeeper still warns on a browser download. | Needs a secret added to the repository |
| Signed | Apple Developer ID and notarisation: double-click install, no warnings, permissions survive updates, Homebrew cask (Homebrew accepts only apps that pass Gatekeeper). | Needs an Apple Developer account |

## 13. Success measures

There is no telemetry, so success is judged by the acceptance list above and by use:

- Rahul leaves it on for a working week.
- Fewer than one wrong jump a day.
- No visible effect on battery life with a laptop on its own.

## 14. Risks

| Risk | Likelihood | What happens | Mitigation |
| --- | --- | --- | --- |
| The model that works in simulation is less accurate on a real face | Medium | Missed or wrong jumps | Honest calibration grade; live preview shows the numbers; sensitivity setting; first hands-on test is the next step |
| Face analysis costs more battery than hoped | Medium | People switch it off | Still-frame gate; low rates; camera off rules; measure with `--selftest` on real hardware |
| Unsigned app: permissions need re-granting after an update | High | Annoyance after each update | "Reset and Ask Again"; a stable self-signed certificate (R-4) or Developer ID removes it |
| macOS 27.3 makes the window-control permission a multi-step grant | High for option S-11, none for the core | The "bring that window to the front" option becomes awkward to enable | The option is off by default and the core needs only the camera; decide after 27.3 ships whether to keep it |
| macOS 13 and 14 cannot be tested on GitHub's machines (macOS 14 machines were retired on 2 November 2026) | Medium | A fault on older systems would go unnoticed | Test by hand on such a Mac, or raise the minimum to macOS 15 |
| A camera in a laptop lid sees the user from below and to one side | Medium | Weaker separation for some desks | Calibration is per desk and assumes nothing about camera position; advice in troubleshooting |
| Users who move only their eyes | Medium | Looks near the border are missed | "Eager" setting; planned eye-led prediction |
| macOS changes privacy or Vision behaviour | Low | Breakage | Built on long-standing public interfaces only |

## 15. Decisions needed from Rahul

1. **Public or private.** Other people can install and update only from a public repository.
2. **Licence.** The repository carries an MIT licence as a proposal.
3. **Name.** "LookLeap" was free on GitHub on 11 December 2026. "GlanceHop" was not.
4. **Signing.** Free: a self-signed certificate as a repository secret, which keeps permissions across updates (you would need to add the secret). Paid: an Apple Developer account (99 US dollars a year), which also removes the install warning.
5. **Saccade.** Keep as a separate, larger project, or retire it in favour of LookLeap.
6. **Windows.** Go-ahead for the build described in the Windows requirements.

## 16. Roadmap

| Version | Content |
| --- | --- |
| 0.1 | This build. |
| 0.2 | Fixes from the first hands-on test. Processor and memory measured on real hardware. Releases signed with a stable self-signed certificate so that permissions survive updates. |
| 0.3 | Learn from the mouse: when the user moves the cursor to a display by hand, treat it as a correction and refine the calibration. Wrong-jump counter in the menu. |
| 0.4 | Eye-led prediction: use the eyes' head start to cut the delay, calibrated with one extra step. |
| 1.0 | Signed and notarised; one-line installer; Homebrew cask; public release. |
| Later | Per-app exclusions (never jump while a game or a screen share is in front); window focus on the same display; a settings window. |

## 17. Sources

See [SOURCES.md](SOURCES.md).
