# LookLeap for Mac

**Look at another display and your cursor is already there. Look elsewhere on it and the cursor comes along.**

> This is the **Mac** version. On Windows? Get **[LookLeap for Windows](https://github.com/jatsrahul/lookleap-windows)**.

LookLeap is a small menu-bar app for Macs with two or more displays. Through a camera you choose it
works out where you are looking, and saves you the trip with the mouse:

- **Jump:** look at another display and the cursor is on it.
- **Follow:** look at another part of the same display and the cursor goes there.
- **Scroll:** double blink or press a shortcut, then look up or down and the page moves.
- **Send:** press a shortcut and the window you are using moves to the display you face.
- **Focus:** the window you look at comes to the front, ready for typing.

Free and open source (MIT). Everything happens on your Mac: no picture is saved or sent anywhere,
there is no account and nothing runs in the cloud.

## Install

You need macOS 13 (Ventura) or later, two or more displays, and a camera (the built-in one is fine).

**With one command** (recommended; needs Apple's free developer tools):

```sh
git clone https://github.com/jatsrahul/lookleap.git && cd lookleap && ./install.sh
```

It builds the app on your Mac (about a minute), copies it to Applications and starts it. If the
developer tools are missing it tells you the one command that installs them (`xcode-select --install`).
Installed this way, macOS keeps LookLeap's permissions when you update.

**Without developer tools:** download `LookLeap-<version>.zip` from the
[Releases page](https://github.com/jatsrahul/lookleap/releases), unzip it and move LookLeap to
Applications. The app is not signed with a paid Apple certificate, so macOS blocks the first launch:
open **System Settings > Privacy & Security**, scroll to the message about LookLeap and click
**Open Anyway**. This is needed once.

**Already have it?** Click the eye in the menu bar, then **Check for Updates**.

To remove it: `./uninstall.sh` (add `--purge` to delete the settings as well).

## Set it up

1. **Find the eye** at the right of the menu bar and click it.
2. **Click Calibrate…** and allow the camera. A dot appears nine times on each display. Look at each
   one the way you naturally would, turning your head as much as you usually do. It takes about
   twenty seconds per display, and the result is saved by itself.
3. **Look at another display.** The cursor follows.
4. **Click "Turn on all eye features"** on the *Eyes (beta)* card for following, scrolling, sending
   and focus. macOS then asks for one more permission (see [Permissions](#permissions)).

Calibrate again when you move the camera, a display or your chair for good. One calibration is kept
for each arrangement of displays and each camera, so a desk at home and one at work need it once each.

> **Coming from 0.2?** Calibrations made before 0.3 have five dots per display, which is not enough for
> the eye features. LookLeap tells you when it starts and offers to make a new one.

## The eye features

All of them are switches on the **Eyes (beta)** card of the panel, off until you turn them on.

| Feature | How to use it |
| --- | --- |
| **Follow my eyes inside a screen** | Take your hands off, look at another part of the screen and keep looking for about half a second. The cursor goes there, once. It stays put while you read, and never moves while you type or use the mouse. |
| **Bring the cursor to where I look when I touch the mouse** | Look somewhere, then nudge the mouse. The cursor appears where you look. |
| **Scroll with my eyes** | Look at the screen the cursor is on. Press **Control-Option-Command-S**, or blink twice slowly (eyes shut for about a third of a second each time). A small label says scrolling is on. Look higher or lower to scroll; further is faster. The same again, or any touch of the mouse or keyboard, stops it. |
| **Send window to the screen I'm facing** | Look at the other screen and press **Control-Option-Command-M**. |
| **Also bring that window to the front** | After a jump, the window under the cursor comes forward and takes the keyboard. |
| **Cursor lands: Where I look** (Options card) | A jump lands in the part of the screen you are looking at, not where the cursor was last. |

<p>
  <img src="docs/images/panel-eyes.png" alt="The Eyes card, here waiting for a new calibration" width="300">
</p>

*The panel turns orange when a feature is waiting for something, here a new calibration.*

**How exact is it?** A webcam sees roughly which *part* of a screen you look at, not which word.
Expect to land within a few centimetres, more exact across than up and down, and let your hand do
the rest. Turning your head a little with your eyes helps a lot. LookLeap tests during calibration
whether your eyes improve the result and uses the head alone where they do not.

## The panel

| Card | What it does |
| --- | --- |
| Switch at the top | On and off. Also **Control-Option-Command-G**. When off, the camera is off. |
| Calibration | How well the displays can be told apart, and **Calibrate…**. |
| Camera | The built-in camera, a USB camera or an iPhone. **Live Preview** shows what the camera sees and where LookLeap thinks you are looking. |
| Speed | How long a look must last before the cursor jumps: 0.1 s, 0.2 s (default), 0.35 s or 0.6 s. |
| Near the screen edge | How far past the border between two displays a look must land. |
| Options | Where the cursor lands, the ring that shows where, ignoring looks at your phone; under *More options* battery, start at login, the shortcut, learning from the mouse and the update check. |
| Eyes (beta) | The eye features above. |
| Permissions | What is allowed, and **Reset and ask again** when something looks allowed but does not work. |

## Rules it follows

- **Your hand always wins.** While you move the mouse, and for a second after, the cursor never jumps. It never jumps during a drag.
- **A glance is not a look.** The look has to rest on the other display for a moment (0.2 s by default).
- **The bezel belongs to nobody.** Looking at the border between two displays does nothing.
- **Looking away does nothing.** Your phone, the keyboard and the person at the door are not displays.
- **When in doubt, do nothing.** No face, two candidates, a blurred frame: the cursor stays put.

## Privacy

- Camera frames are analysed in memory by Apple's Vision framework and discarded. Nothing is written to disk.
- LookLeap stores one small file, `~/Library/Application Support/LookLeap/state.json`: your settings and the calibration numbers. No pictures.
- The only network request is the update check: one request a day to GitHub for this project's public release record. It carries no identifier. Switch it off under Options and LookLeap makes no network request at all.

## Battery and memory

The camera is what costs power, so LookLeap switches it off whenever watching could not lead to a jump:

- only one display is connected (a laptop away from the desk costs nothing);
- the screen is locked or asleep;
- nobody has been in view for a minute (it comes back at your next keystroke or mouse move);
- you switched LookLeap off, or chose to keep the camera off on battery.

While it is watching it analyses about 10 small frames a second, rising to 20 only while a look is
being confirmed, and half that in Low Power Mode. Following inside a screen and
scrolling need more: up to the camera's full rate. A frame in which nothing moved is not analysed
again. Face analysis is never allowed more than a fifth of one processor core at rest: on a slow
Mac LookLeap analyses fewer frames rather than use more power.

## Permissions

| Permission | Needed for | When it is asked |
| --- | --- | --- |
| Camera | Seeing which way you face | The first time you calibrate |
| Window control | Scrolling, sending windows, bringing windows to the front | When you turn one of them on |

"Window control" is what macOS calls **Accessibility** up to macOS 26, and "Device Control and Data
Access" or "System & App Protection Override" on macOS 27. Moving the cursor needs no permission.
LookLeap never asks for Input Monitoring or Screen Recording.

If you installed the downloaded zip, macOS sees each update as a different app and asks again.
LookLeap notices, clears the old answer and brings you to the right page.

## Troubleshooting

- **Nothing happens.** Open the panel: the line at the top says why (off, needs calibration, no camera permission, one display, nobody in view).
- **"Eye features are waiting for a new calibration".** Click Calibrate….
- **Scrolling does not start with a blink.** Blink slower, or use Control-Option-Command-S. Live Preview shows how open it thinks your eyes are; if that number hardly changes when you shut them, glare on glasses or poor light is hiding them.
- **The label says it cannot scroll, or windows do not move.** Window control is missing: Permissions > Reset and ask again.
- **Follow lands beside where I look.** Turn your head a little more, recalibrate, and light your face from the front or the side.
- **Wrong display, or late.** Recalibrate. Open Live Preview to check that the camera sees your whole face.
- **It jumps when I look at the edge of a display.** Choose Careful near the screen edge. **It needs too much of a turn:** choose Eager.
- **Health report.** `scripts/doctor.sh` prints displays, cameras, permissions and a cursor and vision check.

## How it works

1. A camera frame goes to Apple's Vision framework, which returns the head's direction and the positions of the eyes and nose.
2. Calibration records what those numbers are while you look at nine dots on each display. Each display becomes a patch in "measurement space".
3. For every analysed frame LookLeap asks which patch the numbers are nearest to, and by how much.
4. If the answer is a different display from the one the cursor is on, clearly and for long enough, and your hands are off the mouse, the cursor moves there.

The decision logic lives in `Sources/LookLeapCore`, plain Swift with no Apple-only code, and is
covered by unit tests and by simulated working sessions. Camera, Vision, cursor and menu are in
`Sources/LookLeapMac`. The product requirements are in [docs/PRD-macos.md](docs/PRD-macos.md)
and [docs/PRD-windows.md](docs/PRD-windows.md); `docs/PRD.html` is the same content as one page
with pictures of every screen (download it and open it in a browser).

## What has been tested

Version 0.3.0 passes 266 automated tests on macOS 15, 26 and 27, and a whole session with the real app
and recorded footage in place of the camera. The jumps between displays have been tried by a person at a real desk with two displays;
the eye features new in 0.3 have not been used by a person yet. Details: [docs/TESTING.md](docs/TESTING.md).

## Credit

The switching rules (a short dwell, the hand always wins, a cooldown) follow the ones worked out
by the open-source [eye-tracker](https://github.com/bugraskl/eye-tracker) project by Buğra Şıkel.
No code from it is used here.

## Licence

MIT. See [LICENSE](LICENSE).
