# Posture app architecture plan

Dec 23, 2026 · @e

A native Swift menu bar app that watches for tech neck and an open mouth, and makes you get up on a set interval. All processing and storage stay on the Mac.

## Version one

Three features, each with a nudge matched to how urgent it is.

| Feature | Triggers when | Nudge |
| --- | --- | --- |
| Posture and tech neck | Your head stays forward of your own calibrated baseline | Notch pop-up with a photo |
| Open mouth | Your lips stay slightly apart and still, so not talking | Notch pop-up with a photo |
| Walk timer | You reach 45 minutes of Mac use (adjustable) | Full-screen prompt: walk or snooze |

## How it fits together

*Diagram: Every nudge passes through one manager (app architecture · inputs to log)*

+ Camera sampler · 2-second burst every 30 seconds · Vision finds the face, lips and shoulders
+ Presence tracker · Keyboard, mouse, lock and sleep · Decides whether you are at the Mac
+ Posture check · Compares you with your baseline
+ Mouth check · Open and still, not talking
+ Walk timer · Counts time at the Mac, 45 minutes by default · Resets after 5 minutes away
+ Nudge manager · Holds nudges during calls and pauses, and spaces out repeats · Picks the right kind of nudge for each trigger
+ Notch pop-up · Posture and mouth flags, with the photo · Fixed it, or wrong call
+ Walk screen · Takes over every display · Walk, or a snooze that keeps shrinking
+ Local log · Flags, walks, snoozes and photos, stored only on this Mac
+ Camera sampler → Posture check
+ Camera sampler → Mouth check
+ Presence tracker → Walk timer
+ Posture check → Nudge manager
+ Mouth check → Nudge manager
+ Walk timer → Nudge manager
+ Nudge manager → Notch pop-up
+ Nudge manager → Walk screen
+ Notch pop-up → Local log
+ Walk screen → Local log

Detectors only report what they see. The nudge manager alone decides whether to interrupt you, so the rules for calls, pauses and repeats live in one place.

## Detection rules

Every threshold below is a starting guess, to be tuned from your own logged numbers.

### Sampling

- The camera stays on while you use the Mac, so the green light is steady rather than blinking.
- Every 30 seconds the app analyzes a 2-second burst of about 10 frames, then ignores the feed until the next one.
- A burst that looks bad triggers a second burst 10 seconds later. Both must agree before anything is flagged.
- The camera turns off when the Mac locks or sleeps, or when you leave.

### Posture

- No model training. You record two short samples: sitting tall, and sitting how you slouch when focused.
- Each burst measures face size, face height in the frame, and the distance from chin to shoulders.
- A flag means those numbers sit closer to your slouch sample than your tall one.
- Moving the laptop or changing chairs shifts the numbers, so recalibrating is one click in the menu.

### Open mouth

- Measures the gap between the lips divided by face height, so distance from the screen doesn’t matter.
- Gap open and steady across the burst: flag. Gap changing: talking, chewing or yawning, so ignore.
- It detects an open mouth, not whether you are breathing through it.

### Walk timer

- Counts time you are present: recent keyboard or mouse input, or a face in view, so watching a video counts.
- Five minutes away resets it.
- Choosing “walk” only counts as a walk if you are then away for at least three minutes.

## Nudges and proof photos

### Notch pop-up

- A small black panel grows out of the notch, shows the photo and one line such as “Head’s forward”, then shrinks back after about 5 seconds.
- macOS has no Dynamic Island for apps to use, so this is a custom floating window. On a screen without a notch it appears as a pill at the top center.
- It never takes keyboard focus, so it won’t interrupt typing.
- After a flag, the same type stays quiet for 10 minutes.
- Two buttons: “Fixed it” and “Wrong call”. Wrong calls are logged and used to tune the thresholds.

### Walk screen

- Covers every display with two choices: go for a walk, or snooze.
- Snoozes shrink each time: 5 minutes, then 3, then 1.

### During calls

- All nudges wait while the microphone is in use, and no photos are taken.
- Screen sharing with the microphone off can’t be detected reliably, so the menu has a one-click pause.

### Photos

- The photo is a frame from the burst that confirmed the flag, so it shows the actual moment.
- It is cropped to your head and shoulders, which keeps most of the room and other people out.
- Photos stay in the app’s private folder on this Mac, are never uploaded, and are deleted after 30 days.
- Photos can be switched off without losing the nudges.

## Tech and data

Everything is built into macOS, with no server and no third-party libraries.

| Part | Choice |
| --- | --- |
| App | Swift and SwiftUI, living in the menu bar (`MenuBarExtra`) |
| Pop-up and walk screen | AppKit floating windows (`NSPanel`) hosting SwiftUI views |
| Camera | AVFoundation at low resolution |
| Face and shoulders | Apple Vision: face landmarks and body pose |
| Presence | System idle time plus lock and sleep notifications |
| Storage | SwiftData, with photos as files on disk |

The log holds four kinds of record:

- **Flag:** time, type, measurements, photo, and your response
- **Walk prompt:** time, snoozes used, and whether you really left
- **Calibration:** the tall and slouch measurements, and when they were taken
- **Daily summary:** time at the Mac, flags by type, walks taken and skipped

## Build order

1. **Walk timer:** menu bar app, presence tracking, walk screen and log. Useful on its own.
2. **Camera test:** live posture and mouth numbers on screen, with no nudges.
3. **Go or no-go:** use it for a few days. Continue only if tall and slouched, and closed and slightly open, give clearly different numbers.
4. **Notch pop-up and photos:** connect the detectors that passed.
5. **Stats view:** daily flags, walks and snoozes.

## Risks

- **Small mouth gaps may be too subtle** for a webcam, especially in dim light. If the test fails, only wide-open mouths get flagged.
- **Leaning in looks like tech neck** from the front. The confirming burst helps but won’t catch every case.
- **Rolled shoulders are hard to see** from the front, so version one targets head position only.
- **A closed lid blocks the camera.** With an external monitor and no other webcam, only the walk timer works.
- **Battery cost is unmeasured.** Keeping the camera on is likely the biggest drain, so the camera test should measure it.
