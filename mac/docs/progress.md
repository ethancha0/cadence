# Progress

## Step 1: walk timer (built 2026-12-23, waiting on Ethan's checks)

Menu bar app, presence tracking, walk nudge, log, and the no-camera notice.

### Changes to the plan
1. **Lid open or closed both work.** The walk timer never depends on a camera.
2. **No-camera notice.** Sent when a session starts without a usable camera, and each time the camera is lost. A session starts at launch, or on return after 30 minutes away.
3. **What counts as a camera.** A wired webcam, or the built-in one with the lid open. iPhones are skipped because they are listed whenever they're nearby. Virtual cameras are skipped too.
4. **Video counts as presence** through apps that keep the display awake, since there's no face detection yet. `caffeinate` is ignored.
5. **Choosing "walk" dims every display for 5 minutes** with a countdown and an X at the top left (Ethan, 2026-12-23). Finishing it resets the timer. Coming back early doesn't end it.
6. **Cancelling a walk** still counts if you were away for 3 minutes. Otherwise it works like a snooze. Without choosing "walk", 5 minutes away resets the timer.
7. **The 1-minute snooze repeats**, so there's always a way out.
8. **Microphone use holds the walk nudge** until 10 seconds after it stops. This includes dictation. Siri's always-on listener is ignored, and the menu can ignore any other app.
9. **Pause lasts 1 hour**, then ends by itself.
10. **The walk nudge drops out of the notch** instead of covering the screen, which was too disruptive (Ethan, 2026-12-23). It stays open 10 seconds, shrinks to a pill beside the notch until answered, and drops down again every 5 minutes. Hovering opens it. It appears on the display with the pointer, from the top edge if there's no notch.
11. **Reset session** is in the menu and on the nudge, for breaks the app missed. It isn't counted as a break.
12. **Lock and sleep are checked on every tick** rather than through notifications.

13. **The island stays beside the notch all the time** (Ethan, 2026-12-23), showing minutes at the Mac this session and a little person who walks while the clock runs. Hovering opens it right away, with Reset and Pause, and it closes as soon as you leave (Ethan, 2026-12-23). A menu item hides it, and nudges still appear.
14. **The session time keeps counting after a walk is due.** The walk countdown is separate and stops there.
15. **Pausing the timer stops the clock and all walk nudges** until you resume, reset, or are away for 5 minutes. "Pause nudges for 1 hour" is different: the clock keeps running.

### Known limits
- Staying in your seat through the whole dimmed countdown counts as a walk.
- Two minutes without input or video stops the count until you're back.

### Needs a manual check
- Dimmed walk screen: countdown, X, "Walk done" clearing when you're back, and every display
- Walk nudge: clicks and hovering, over a full-screen app, on an external display, and with displays plugged in or out
- The island: hovering, Reset, Pause, clicking menu bar items near it, over a full-screen app
- No-camera notice when the lid closes on an external display
- Locking the Mac for 5 minutes resets the timer
- Open at login (from a copy in Applications)

## Step 2: camera test (built 2026-12-23)

**Camera test…** in the menu opens a window with a live preview, live numbers and recorded poses. No nudges. The camera is on only while the window is open and the Mac is unlocked.

- Numbers: face size, face position, chin to shoulders, lip gap, lip movement. Head tilt is an addition to the plan.
- Each sample is the median of 10 frames over 2 seconds. Only numbers are saved, separately per camera.
- "Yes, clearly" means the samples don't mix and the space between them is at least as wide as either group's spread. It needs 3 of each.
- Checked on a still portrait: lips, chin, shoulders and tilt found, about 25 ms per frame on the M1 Pro. Not yet checked on a live camera.

### Go or no-go (step 3)
First samples, 2026-12-23: 20 poses in one 3-minute session on the built-in camera.

- **Mouth: go.** Lip gap is 0.002 closed and 0.028 to 0.033 open. Movement barely separates open from talking, but the size of the gap also does.
- **Posture: left for the end** (Ethan, 2026-12-23). Deep slouches show up in head tilt (13.5 degrees or more, against 5.1 or less in every other sample). Mild ones look like sitting tall. Face size also jumps when leaning in, so it can't be used alone.
- **Chin to shoulders was never measured** in any sample. Find out whether the shoulders were out of view or missed.
- Still to do: samples from other days and other light. Battery cost of leaving the camera on is unmeasured.

## Step 4: open-mouth nudge (built 2026-12-23, waiting on Ethan's checks)

Mouth only. Posture comes at the end.

- **Looking:** a 2-second burst every 30 seconds. If your mouth is open and still, a second burst 10 seconds later has to agree.
- **Limits, from Ethan's samples:** a gap of at least 0.017 of face height, with movement of at most 0.0115. They get all 20 samples right, but were also set from those samples.
- **Nudge:** drops out of the notch once for 6 seconds, with the photo, "Wrong call" and "Fixed it". Then quiet for 10 minutes.
- **Camera:** on while you're at the Mac. Off when you've been idle for 2 minutes, during a walk, during "Pause nudges for 1 hour", when locked, and while the camera test is open. Pausing the timer doesn't turn it off.
- **Calls and dictation:** the camera stays on so its light doesn't blink, but nothing is measured or photographed.
- **Photos:** only taken in the second burst, cropped to head and shoulders, and only saved if flagged. In `~/Library/Application Support/PostureApp/Photos`, deleted after 30 days. The menu can turn them off.
- **Log:** each flag keeps its time, camera, gap, movement and answer. Wrong calls don't change the limits by themselves yet.
- "Show mouth nudge now" in the menu takes a photo and shows the nudge without logging it.

### Needs a manual check
- The live camera: starting, the photo, a real open mouth, and closing the lid
- Battery with the camera on. CPU on the M1 Pro (debug build): the island alone is about 0.1 to 0.3% of one core. With the camera on it is about 6%, nearly all of it macOS delivering frames, plus about 1% for the checks.
- Glasses, a hand on the face, eating, and dim light

## Step 5: stats (built 2026-12-23, waiting on Ethan's checks)

**Stats…** in the menu: the last 7 or 30 days as charts or a table. Pointing at a day shows it in every chart.

- **Time at your Mac:** the average leaves out days the app didn't run.
- **Walk breaks:** walks you finished, plus times you left after a nudge. The same count as the menu.
- **Open-mouth nudges:** wrong calls are left out and counted separately.
- **Snoozes:** cancelled walks are counted separately.
- A walk nudge left open when the app quits has no ending, so it never counts as a break. Breaks taken before a nudge aren't logged either.

## Cadence in the notch (built 2026-12-23, waiting on Ethan's checks)

The app moved into the Cadence repo as `mac/`, and the island shows your calendar.

- **What's a time block:** whatever is on your calendar in Cadence: Google Calendar events, plus blocks drawn on the Week page. They're treated the same. All-day events and skipped blocks are left out.
- **Read-only** (Ethan, 2026-12-23). Cadence's session mode is going away, so there's no Start, Pause or End, no live Cadence timer, and no nudge when a block begins.
- **Beside the notch:** "22m left" during an event, "in 8m" from 10 minutes before, and session time otherwise. If two overlap, the one that started last. A walk nudge takes over as before.
- **On hover:** what's on or how long you're free, what's next, then the session row as before.
- **A session** is a stretch at the Mac that ends after 30 minutes away, or a reset (Ethan, 2026-12-23: a long break, such as closing the lid for a while). Before, any 5 minutes away ended it, a walk included. The walk countdown still resets after 5.
- **Asking:** every 60 seconds while you're at the Mac, and right away when you come back. Offline, it keeps counting down for 15 minutes, then goes back to session time.
- **Signing in:** **Sign in to Cadence…** in the menu, with the website's email and password. The tokens are in the Keychain and the password isn't kept.
- **When a calendar fails**, the island doesn't say you're free, and the menu says why.

### Needs a manual check
- Signing in, quitting and reopening: still signed in
- Wi-Fi off: the countdown keeps going
- Hovering over the taller island, and the wider pill next to your menu bar items
- To try a build against another deployment: `defaults write com.ethan.postureapp cadenceURL https://…` (`defaults delete` to undo)

## For posture, at the end
- Add the neutral zone between the tall and slouched samples, sized from the recorded samples.
- Dorso's AirPods mode is worth a look for lid-closed posture checks.
