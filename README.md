# LookLeap

**Look at another display and your cursor is already there.**

LookLeap is a small menu-bar app for Macs with two or more displays. It watches which
way your head is turned through a camera you choose and, when you look at another
display, puts the cursor on it, back where you last left it on that display. No dragging the
mouse across screens and no hunting for the pointer.

Everything happens on your Mac. No picture is saved or sent anywhere, there is no account
and nothing runs in the cloud.

> **Status: first test build** (0.1.1 in this repository, 0.1.0 on the Releases page). It passes
> its automated checks on macOS 15, 26 and 27. Nobody has used it at a real desk yet. See
> [What has been tested](#what-has-been-tested).

## Install

You need macOS 13 (Ventura) or later and Apple's free developer tools.

```sh
git clone https://github.com/jatsrahul/lookleap.git
cd lookleap
./install.sh
```

The script builds the app on your Mac (about a minute the first time), copies it to your
Applications folder and starts it. If the developer tools are missing it tells you the one
command that installs them (`xcode-select --install`).

No developer tools? Download `LookLeap-<version>.zip` from the repository's Releases page, unzip
it and move LookLeap to Applications. Because the app is not signed with a paid Apple certificate,
macOS blocks the first launch: open **System Settings > Privacy & Security**, scroll to the
message about LookLeap and click **Open Anyway**. This is needed once.

To remove it: `./uninstall.sh` (add `--purge` to delete the settings as well).

## First run

1. Look for the eye icon at the right of the menu bar and choose **Calibrate…**.
2. macOS asks whether LookLeap may use the camera. Allow it.
3. A dot appears on each display in turn. Look at each dot the way you naturally would.
   It takes about ten seconds per display.
4. Press Return to save. Now look at another display.

Calibrate again when you move the camera, a display or your chair. LookLeap keeps one
calibration for each arrangement of displays and each camera, so a desk at home and a
desk at work each need calibrating only once.

## The menu

| Item | What it does |
| --- | --- |
| Turn On / Turn Off | The master switch. Also on Control-Option-Command-G. When off, the camera is off. |
| Calibrate… | Teach LookLeap where your displays are. |
| Camera | Pick the built-in camera, a USB camera or an iPhone. **Live Preview…** shows what the camera sees and what LookLeap makes of it. |
| Speed | How long a look must last before the cursor follows: 0.1 s, 0.2 s (default), 0.35 s or 0.6 s. |
| Near the Screen Edge | How far past the border between two displays a look must land. |
| Options | Return to where the cursor was or always land in the middle; a ring that shows where the cursor landed; ignore looks at your phone or desk; bring the window under the cursor to the front; keep the camera off on battery; start at login; update check. |
| Permissions | Shows whether Camera and Accessibility are allowed, and repairs them. |
| Check for Updates… | Looks for a newer release on GitHub and installs it with one click. |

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
being confirmed, and half that in Low Power Mode. A frame in which nothing moved is not analysed
again. Face analysis is never allowed more than a fifth of one processor core at rest: on a slow
Mac LookLeap analyses fewer frames rather than use more power.

## Permissions

| Permission | Needed for | When it is asked |
| --- | --- | --- |
| Camera | Seeing which way you face | The first time you calibrate |
| Window control | Only for the option "Also Bring That Window to the Front" | When you switch that option on |

"Window control" is what macOS calls Accessibility up to macOS 26, and "Device Control and Data
Access" or "System & App Protection Override" on macOS 27.

Moving the cursor needs no permission. LookLeap never asks for Input Monitoring or Screen Recording.

After an update macOS may ask for the camera again, or show a permission as allowed although it
no longer works. LookLeap is not yet signed with a certificate, so macOS sees each version as a
different app. Choose **Permissions > Reset and Ask Again**.

## Troubleshooting

- **Nothing happens.** Open the eye menu: the first line says why (off, needs calibration, no camera permission, one display, nobody in view).
- **Wrong display, or late.** Recalibrate. Light your face from the front or the side, not from behind. Open **Camera > Live Preview…** to check that the camera sees your whole face.
- **It jumps when I look at the edge of a display.** Choose **Near the Screen Edge > Careful**.
- **It does not jump unless I turn my head a lot.** Choose **Near the Screen Edge > Eager**, and recalibrate while looking the way you naturally do.
- **Health report.** `scripts/doctor.sh` prints displays, cameras, permissions and a cursor and vision check.

## How it works

1. A camera frame goes to Apple's Vision framework, which returns the head's direction and the positions of the eyes and nose.
2. Calibration records what those numbers are while you look at five dots on each display. Each display becomes a patch in "measurement space".
3. For every analysed frame LookLeap asks which patch the numbers are nearest to, and by how much.
4. If the answer is a different display from the one the cursor is on, clearly and for long enough, and your hands are off the mouse, the cursor moves there.

The decision logic lives in `Sources/LookLeapCore`, plain Swift with no Apple-only code, and is
covered by unit tests and by simulated working sessions. Camera, Vision, cursor and menu are in
`Sources/LookLeapMac`. The product requirements are in [docs/PRD-macos.md](docs/PRD-macos.md)
and [docs/PRD-windows.md](docs/PRD-windows.md); `docs/PRD.html` is the same content as one page
with pictures of every screen (download it and open it in a browser).

## What has been tested

See [docs/TESTING.md](docs/TESTING.md).

## Windows

Not built yet. The plan is in [docs/PRD-windows.md](docs/PRD-windows.md).

## Credit

The switching rules (a short dwell, the hand always wins, a cooldown) follow the ones worked out
by the open-source [eye-tracker](https://github.com/bugraskl/eye-tracker) project by Buğra Şıkel.
No code from it is used here.

## Licence

MIT. See [LICENSE](LICENSE).
