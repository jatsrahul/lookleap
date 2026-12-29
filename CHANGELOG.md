# Changelog

## 0.3.0

- New: "Follow my eyes inside a screen". When your look comes to rest on another part of the same display and your hands are off, the cursor goes there.
- New: a shortcut for scrolling with your eyes, Control-Option-Command-S. It works where a double blink is hard to see.
- New: "Turn on all eye features", one button for everything.
- Fixed: scrolling, landing where you look and touch-to-appear did nothing with a calibration made before 0.3, and hardly said so. Every calibration now has nine dots per display, and LookLeap tells you at once when a feature is waiting for a new one.
- Fixed: a finished calibration was lost when it was closed with the wrong key. A good one now saves itself.
- Fixed: "Also bring that window to the front" was ignored by macOS 14 and later. It is now on the Eyes card.
- Fixed: after an update macOS could show a permission as allowed although it no longer applied. LookLeap clears the old answer and asks again.
- "Send window" and scrolling now say why when they cannot do what you asked.
- Where you look is worked out more carefully: your eyes take part only where the calibration shows that they help.

## 0.2.0

- A coloured control panel in place of the menu.
- Eye features (beta): land where you look, bring the cursor when you touch the mouse, scroll with a double blink, send a window to the display you face.
- Learns from how you use the mouse when you sit differently.

## 0.1.1

Not released yet.

- The buttons that open System Settings now work across macOS versions: they try the current address of the privacy page first, then the older one, then the Privacy & Security page itself.
- The permission for bringing windows to the front is called "Window control" in the menu, because macOS 27 renamed it.
- Tested on macOS 15, 26 and 27 build machines.

## 0.1.0

First test build.

- Menu-bar app: on/off, camera picker, calibration, live preview.
- The cursor jumps to the display you look at and returns to where it was on that display.
- Camera stays off with one display, while the screen is locked and when nobody is in view.
- Permission check and repair for Camera and Accessibility.
- Update check against GitHub releases, with one-click install.
