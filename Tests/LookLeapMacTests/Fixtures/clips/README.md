# Head-turn footage for end-to-end checks

Three eight-second clips of a computer-generated man at a desk (not a real person), cut into ten
pictures a second. They stand in for a camera in automated runs: the real face analysis reads
them, the real engine decides, and the real cursor is moved.

- `A`: looks at the camera, then towards the left edge of the picture and stays there.
- `B`: right, left, down at a phone, right again.
- `C`: left, straight ahead, then far right and right.

`scenario.json` says which stretch of which clip is played when, and what the cursor must do.
