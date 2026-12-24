# To do before combining with Cadence

Written 2026-12-23. What's left in this app, in order. What's already built and why is in `progress.md`. The Cadence work is in `cadence-handoff.md`.

Work on one numbered section at a time, then stop for Ethan to try it.

## 1. Try the mouth nudge for a few days

It's built, but barely tested: the log has one real flag so far (gap 0.043, answered "Fixed it").

- [ ] Use the Mac normally with the watch on. Answer every nudge, **Wrong call** included. Unanswered ones can't be used for tuning.
- [ ] A real slightly open mouth gets flagged, and the photo shows the right moment
- [ ] No flags while talking, eating, drinking, yawning, laughing, or with a hand on your face
- [ ] Glasses on, and glasses off
- [ ] Dim light, bright light behind you, and evening light
- [ ] Sitting close, and leaning back
- [ ] Closing the lid stops the camera cleanly, and opening it starts it again
- [ ] A call holds the nudges, and nothing is photographed during it
- [ ] Battery: note the drain over an hour with the watch on, then an hour with it off, doing similar work. CPU was about 6% of one core with the camera on.

**Move on when:** there are at least 20 answered flags over 3 or more days, and few enough wrong calls that you'd leave it on.

## 2. Tune the mouth check

The limits are in `MouthCheck.Rules` (`PostureApp/Mouth/MouthCheck.swift`). They came from 20 poses recorded in 3 minutes, on one camera, in one light.

| Sample | Lip gap | Movement |
| --- | --- | --- |
| Mouth closed (3) | 0.0015 to 0.0022 | 0.0016 to 0.0026 |
| Slightly open (4) | 0.0276 to 0.0327 | 0.0040 to 0.0065 |
| Talking (3) | 0.0503 to 0.0647 | 0.0166 to 0.0272 |
| Highest closed-mouth reading in any pose | 0.0066 | 0.0032 |
| **Limit now** | **at least 0.017** | **at most 0.0115** |

- [ ] Record more samples with **Camera test…** on other days and in other light, at least 3 of each pose each time
- [ ] Compare wrong calls with fixed ones, by gap and movement. Both are saved on every flag.
- [ ] Adjust the limits by hand if the two groups separate. Add the new samples as test cases in `MouthTests.swift`.
- [ ] Decide whether wrong calls should adjust the limits automatically. The plan wanted this. By hand is enough unless wrong calls keep coming.
- [ ] Decide whether limits should be per camera. Samples already store the camera's name, but the limits are shared.
- [ ] If yawns or chewing get through, look at time as well: ask for two confirming bursts before loosening or tightening the gap

## 3. Posture

Not started, beyond the numbers in the camera test. Head tilt is the only number so far that separates anything.

| Sample | Head tilt, degrees |
| --- | --- |
| Sitting tall (5) | -3.5, -0.1, 0.0, 2.2, 3.3 |
| Slouched (5) | 3.6, 3.6, 13.5, 14.1, 14.9 |
| Highest in any other pose | 5.1 |

So deep slouches are easy and mild ones look like sitting tall. Face height rises when you lean in, but it also moved in the mouth samples, so it can't decide alone.

### 3a. Better numbers first
- [ ] **Find out why chin to shoulders was never measured.** It's empty in all 20 samples. In the camera test, check whether the shoulder dots show up. If they're in view and missed, the cause is in `FaceAnalyzer.shoulders` (confidence above 0.3, both shoulders required, and close to the face). If they're out of view, drop this number.
- [ ] Record tall, mild and deep slouches on 3 or more days, with the laptop in its usual spots
- [ ] Record the look-alikes: reading something low on the screen, looking down at the keyboard, leaning in to read, and leaning back
- [ ] **Go or no-go.** Build it if deep slouches still separate across days. If only deep ones do, build it for those only and say so in the app.

### 3b. Build it
- [ ] `PostureCheck`: a pure struct like `MouthCheck`, taking the time as an argument, with a first look and a confirming one
- [ ] Compare against your own tall samples for that camera, not a fixed angle
- [ ] A neutral zone between tall and slouched, where nothing is flagged. From today's samples that's roughly 5 to 13 degrees.
- [ ] Use the same burst as the mouth check, so the camera does no extra work
- [ ] Ask for longer than the mouth check does, such as three bad looks over 2 minutes. Looking down for a moment isn't slouching.
- [ ] Its own quiet time in `NudgeManager`, and spacing from the other two nudges
- [ ] Recalibrate in one click from the menu, for when the laptop or chair moves
- [ ] Until there are tall samples for the current camera, stay off and say why in the menu

### 3c. What it will touch
- `Flag` (`Log/Records.swift`) only has mouth numbers. Add tilt, face height and face position as optional, so the existing log still opens.
- `CameraWatch.typicalPhoto` picks the frame closest to the median **mouth gap**. Posture needs the one closest to the median tilt.
- `IslandContent.Nudge` needs a posture case. The photo layout can be shared.
- `LogStore` counts only flags of kind "mouth" in the stats. Posture needs its own chart.

### Later, maybe
- [ ] AirPods motion for posture with the lid closed. `dorso/` has a working version to learn from (MIT, keep its notice).

## 4. Checks still open from earlier steps

The list in `progress.md` under each "Needs a manual check" still stands. The ones most likely to matter:

- [ ] The new hover: opens and closes right away, and stays centered on the notch
- [ ] Passing over the island on the way to a menu bar item. If it opens too often, try a wait of about 0.08 s.
- [ ] Keep the pointer on the opened island for more than 10 seconds. From the code it may close under the pointer, because opening it always starts a 10-second timer. If so, it should stay open until you leave.
- [ ] Walk nudge over a full-screen app, on an external display, and while plugging a display in or out
- [ ] Locking for 5 minutes resets the timer
- [ ] Open at login, from a copy in Applications

## Before moving to the Cadence repo

- [ ] Sections 1 and 2 done, or good enough to leave running. Posture can happen after the move.
- [ ] No other Claude session is editing this repo
- [ ] Everything is committed (Ethan)
