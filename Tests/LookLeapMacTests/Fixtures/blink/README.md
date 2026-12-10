# Blink footage

Two short clips of computer-generated people (not real persons) blinking, at 24 pictures a second:
`plain` without glasses, `glasses` with thin-framed glasses. They are used to check that the face
analysis can tell closed eyes from open ones, which "Scroll with a double blink" depends on.

`truth.json` lists, for each clip, the frames in which the eyes are plainly closed and plainly
open (judged by eye from the pictures), and what the Windows face analysis measured.
