# Head-turn footage for end-to-end checks

Three eight-second clips of a computer-generated man at a desk (not a real person), cut into ten
pictures a second. They stand in for a camera in automated runs: the real face analysis reads
them, the real engine decides, and the real cursor is moved.

- `A`: looks at the camera, then towards the left edge of the picture and stays there.
- `B`: right, left, down at a phone, right again.
- `C`: left, straight ahead, then far right and right.

`scenario.json` says which stretch of which clip is played when, and what the cursor must do.

Every judged step uses footage in which the head reaches and holds the pose its screen was
calibrated with. Stretches where the head turns close to a profile (clip B 26 to 43, clip C 48 to
70) are left out: Apple's face finder still follows them, the one used on Windows does not, and no
one sits like that at a desk. Three steps are played and reported but not judged; they show how a
calibration made from a single pose treats looks that fall short of it.
