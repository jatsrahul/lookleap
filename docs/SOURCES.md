# Sources

Checked on 10 and 11 December 2026. Where a figure in the requirements came from this project's
own test runs, it is marked "own measurement" and the record is in [TESTING.md](TESTING.md).

## Existing products and projects

| Claim | Source |
| --- | --- |
| Glance Switch: 29.99 US dollars one-time (list 49.99); macOS 14 or later and Windows 10 and 11; moves keyboard focus to the screen, window or split pane you face and brings the pointer along; 300 ms default delay; nine calibration spots per screen; learns from clicks; "only goes online to check your license key and look for updates" | https://glanceswitch.com (read 11 December 2026) |
| Eyeware Beam: 29.99 US dollars one-time; Windows, Linux and macOS; "Multi-Screen Pointer & Mouse Jump" | https://beam.eyeware.tech/pricing/ |
| `jnsahaj/gazectl`: MIT, 134 stars, created 25 March 2026, last push 28 March 2026; Apple Vision head yaw; "moves the cursor to the target monitor and clicks to focus" | https://github.com/jnsahaj/gazectl |
| "Is there any software for Mac which watches out head and focus a window…" | Ask Different, 24 June 2014: https://apple.stackexchange.com/questions/135947/switch-between-monitors-using-camera |
| "In a setup with 3 or more monitors, it can take a long time to move the mouse between monitors…" and "Constantly moving the mouse cursor between the large external monitor and the laptop screen is fatiguing." | Microsoft PowerToys issue 984 (opened 19 December 2019; comment of 3 January 2022): https://github.com/microsoft/PowerToys/issues/984 |
| macOS Head Pointer moves the pointer with the movement of the face or head, using a built-in or connected camera; it lives in System Settings > Accessibility > Pointer Control | Apple Support, "Move the pointer using head pointer on Mac": https://support.apple.com/guide/mac-help/use-head-pointer-mchlb2d4782b/mac |
| Tobii's software offers "warp between monitors", which moves the cursor to the monitor you are looking at | Tobii Help Center, "Features on your Lenovo m70/m90": https://help.tobii.com/hc/en-us/articles/360009397938-Features-on-your-Lenovo-m70-m90 |
| Some Tobii mouse features are disabled when several screens are connected | Tobii Help Center, "Windows Interaction features": https://help.tobii.com/hc/en-us/articles/209525449-Windows-Interaction-features |
| `bugraskl/eye-tracker`: MIT, 20 stars, last push 7 December 2026, "Look at a monitor and your cursor and keyboard focus follow… Windows/macOS/Linux" | GitHub: https://github.com/bugraskl/eye-tracker (repository data read through the GitHub API on 11 December 2026) |
| `shubhendam/LookHop`: Python, MIT, 3 stars, created 22 November 2026 | https://github.com/shubhendam/LookHop |
| `kunalraj0316/gazehop`: Python, MIT, Windows, created 26 November 2026 | https://github.com/kunalraj0316/gazehop |
| `jamiepsm/gazehop`: Python, created 16 November 2026 | https://github.com/jamiepsm/gazehop |
| `aditya1910/glancehop`: Python prototype for macOS with MediaPipe, MIT, created 5 December 2026. This is why the name GlanceHop was not used | https://github.com/aditya1910/glancehop |
| No repository named "lookleap" existed | GitHub repository search, 11 December 2026 |
| Saccade is a source export of eye-tracker 0.3.0 (commit 9644527, 2 October 2026); its switching rules (0.3 s dwell, mouse grace, typing grace, cooldown) and its decision to keep macOS build minutes to a minimum | Rahul's private repository, `personal/apps/saccade`: `UPSTREAM.md`, `DECISIONS.md` (D-009, D-017, D-018), `docs/architecture.md` |
| Saccade's last build run (number 197, 23 October 2026) failed on all 16 jobs within about three seconds, with no failed step recorded | GitHub Actions run 39994077964, read through the gateway on 10 December 2026. Cause not established |

## What a webcam can measure

| Claim | Source |
| --- | --- |
| Webcam gaze estimation is accurate to roughly 4 to 5 degrees on its own benchmark (MPIIFaceGaze: 4.1° to 4.8° for the methods listed; GazeNet 5.4° on MPIIGaze) | "Towards Precision in Appearance-based Gaze Estimation in the Wild", table 2: https://ar5iv.labs.arxiv.org/html/2302.02353v2 |
| L2CS-Net is evaluated on MPIIGaze and Gaze360 | https://arxiv.org/abs/2203.03339 |
| Two 27-inch displays side by side at 65 cm put their centres about 50 degrees apart (24-inch: about 44 degrees) | Geometry: each display is about 60 cm (53 cm) wide; 2 x atan(30 / 65) |
| Apple Vision measured the three test pictures at yaw -43°, 0° and +39° | Own measurement, macOS 15.8 |

## macOS

| Claim | Source |
| --- | --- |
| `CGWarpMouseCursorPosition` "moves the mouse cursor without generating events", in the global display coordinate space | Apple Developer Documentation: https://developer.apple.com/documentation/coregraphics/cgwarpmousecursorposition(_:) |
| After a warp the system suppresses mouse input briefly unless the suppression interval is changed or the mouse and cursor are re-associated | Stack Overflow, accepted answer: https://stackoverflow.com/questions/8215413/why-is-cgwarpmousecursorposition-causing-a-delay-if-it-is-not-what-is |
| Revision 3 of the face-rectangles request "can calculate face pitch, in addition to roll and yaw… all three properties… are now reported in contiguous manner" | Apple's header comment, as reproduced at https://docs.rs/objc2-vision/latest/objc2_vision/static.VNDetectFaceRectanglesRequestRevision3.html ; context in WWDC21 "Detect people, faces, and poses using Vision": https://developer.apple.com/videos/play/wwdc2021/10040/ |
| The landmark request on its own returned yaw -0.785 (45 degrees exactly) and no pitch for a head turned 43 degrees; the face-rectangles request returned -0.743 and a pitch | Own measurement, macOS 15.8, Xcode 16.4 |
| The cursor call takes 0.2 to 0.4 ms and lands exactly where sent | Own measurement |
| About 7.5 ms for one Vision face request on an 8 GB M1 MacBook Air (macOS 27.0, 1280 x 720 input, 100 runs) | Third-party benchmark in the README of https://github.com/radito/faceml . Not LookLeap's own pipeline, which makes two requests per analysed frame |
| macOS remembers a permission against the app's "designated requirement"; for ad hoc signed code that requirement "is tied to that specific version of the code", so "macOS can't reliably track the identity of the code" and repeats the prompt after a change | Apple, TN3127 "Inside Code Signing: Requirements": https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements |
| macOS 27.3 (beta 2 on 16 November 2026) splits "Device Control and Data Access" into "System & App Protection Override" and "Accessibility", adds per-app choices, an ask-every-time option and an indicator; permissions already granted stay in effect | Apple Developer news: https://developer.apple.com/news/?id=oqng0zjk ; Apple Support: https://support.apple.com/en-us/149699 |
| GitHub offers build machines with macOS 15.8, macOS 26.7 (`macos-26`) and macOS 27.0 (`xcode-27`); macOS 14 machines were retired on 2 November 2026 | GitHub runner images: https://github.com/actions/runner-images/blob/main/README.md and the image pages linked from it |
| Homebrew casks "must pass Homebrew's Gatekeeper checks" and must not need Gatekeeper bypassed | Homebrew, "Acceptable Casks": https://docs.brew.sh/Acceptable-Casks |

## Windows

| Claim | Source |
| --- | --- |
| Desktop apps "cannot be individually toggled"; they are controlled by "Let desktop apps access your camera" under Settings > Privacy & security > Camera | Microsoft Support, "Windows camera, microphone, and privacy": https://support.microsoft.com/en-us/windows/privacy/windows-camera-microphone-and-privacy |
| `ms-settings:privacy-webcam` opens the camera privacy page | Microsoft Learn, "Launch Windows Settings": https://learn.microsoft.com/en-us/windows/apps/develop/launch/launch-settings |
| How an app should check for camera access and handle refusal | Microsoft Learn, "Handle the Windows camera privacy setting": https://learn.microsoft.com/en-us/windows/apps/develop/camera/camera-privacy-setting |
| Administrators can set per-app camera rules for unpackaged desktop apps | Microsoft Learn, "Manage camera, microphone, and location access for desktop apps": https://learn.microsoft.com/en-us/windows/client-management/manage-desktop-app-privacy-access |
| `SetCursorPos` moves the cursor to screen coordinates | Microsoft Learn: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setcursorpos |
| DPI awareness should be declared in the application manifest | Microsoft Learn, "Setting the default DPI awareness for a process": https://learn.microsoft.com/en-us/windows/win32/hidpi/setting-the-default-dpi-awareness-for-a-process |
| MediaPipe Face Landmarker outputs 478 three-dimensional landmarks, blendshape scores and transformation matrices | Google AI Edge: https://developers.google.com/edge/mediapipe/solutions/vision/face_landmarker |
| The Face Landmarker bundle is 3.76 MB and contains a BlazeFace detector (128 x 128 input) and FaceMesh V2 (256 x 256 input, 478 points including 10 iris points) | Model listing: https://huggingface.co/litert-community/MediaPipe-FaceLandmarker |
| MediaPipe is Apache-2.0 licensed | https://github.com/google/mediapipe/blob/master/mediapipe/tasks/python/vision/face_landmarker.py |
| SignPath Foundation signs open-source projects free of charge under stated conditions | https://signpath.org/ and https://signpath.org/terms.html |
| Azure Artifact Signing is the renamed Trusted Signing service | https://azure.microsoft.com/en-us/products/artifact-signing |
| .NET 8 and .NET 9 left support on 10 November 2026; .NET 10 is the long-term-support release, supported until 14 November 2028 | Microsoft, ".NET and .NET Core official support policy": https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core |
| Google's prebuilt MediaPipe runtime sends telemetry on all platforms, with no API to disable it; a build from source does not | Google maintainer's reply of 6 July 2026 in https://github.com/google-ai-edge/mediapipe/issues/6291 |
| eye-tracker runs MediaPipe's landmark network through OpenCV instead of the MediaPipe runtime; measured 0.55% of the whole processor on average (9% of one core), 11 ms per analysed frame and about 200 MB of memory on Windows 11 with a Ryzen 7 3700X | The project's README: https://github.com/bugraskl/eye-tracker |
| Windows is testing per-app camera, microphone and location controls for desktop apps; an app whose publisher cannot be verified is "identified as Unsigned" | Windows IT Pro Blog, 23 September 2026: https://techcommunity.microsoft.com/blog/windows-itpro-blog/giving-you-more-control-over-camera-microphone-and-location/4559374 |
| Microsoft Store with an MSIX package: free signing, worldwide, no SmartScreen warnings. Azure Artifact Signing: about 9.99 US dollars a month, individuals in the United States and Canada only. Certificates from an authority: 150 to 300 US dollars a year; the dearest kind no longer gives instant trust. No signature: "strong SmartScreen block" | Microsoft Learn, "Code signing options for Windows app developers": https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options ; "Quickstart: Set up Artifact Signing": https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart |
| Registration on the Microsoft Store is free for individual developers in nearly 200 markets | Windows Developer Blog, 10 September 2025: https://blogs.windows.com/windowsdeveloper/2025/09/10/free-developer-registration-for-individual-developers-on-microsoft-store/ |
| Smart App Control blocks an app it cannot judge when that app is unsigned | Microsoft Support, "Smart App Control Frequently Asked Questions": https://support.microsoft.com/en-us/windows/security/threat-malware-protection/smart-app-control-frequently-asked-questions |
| "Keyboard shortcuts that involve the WINDOWS key are reserved for use by the operating system" | Microsoft Learn, `RegisterHotKey`: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-registerhotkey |
| winget packages must install without user interaction; scripts are not accepted as installers | https://github.com/microsoft/winget-pkgs/blob/master/doc/Policies.md and https://learn.microsoft.com/en-us/windows/package-manager/package/repository |

## Build minutes

| Claim | Source |
| --- | --- |
| GitHub-hosted runners cost 0.062 US dollars a minute for macOS, 0.010 for Windows and 0.006 for Linux (2-core) | GitHub Docs, "Actions runner pricing": https://docs.github.com/en/billing/reference/actions-runner-pricing |
| GitHub Free includes 12 US dollars of Actions compute a month for private repositories; GitHub Pro 18 | GitHub Docs, "Product usage included with each plan": https://docs.github.com/en/billing/reference/product-usage-included |

## Not verified

- How long one face analysis takes in LookLeap on a real Mac with graphics hardware. Only GitHub's virtual Macs were measured.
- Whether the "Open Settings" buttons land on the exact privacy list on macOS 27.3, where Apple is rearranging those pages. LookLeap falls back to the Privacy & Security page.
- Whether macOS 27.3 still shows a prompt when an app asks for the window-control permission.
- Everything in the Windows requirements marked "To prove".
- Reported by research but not re-checked here: that Windows refuses to move the cursor while an administrator window has focus; that a shared, read-only camera reader does not disturb video-call apps; the sizes of the .NET and ONNX Runtime files.
