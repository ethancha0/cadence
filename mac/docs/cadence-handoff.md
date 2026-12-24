# Handoff: put Cadence in the notch

> **Out of date in part (2026-12-23).** Steps 0 to 3 are built, see `progress.md`. Ethan then decided to drop Cadence's session mode, so the island only reads the calendar: Steps 4 and 6 and features 7 to 12 no longer apply as written, nor do `live`, `can_start`, or Cadence blocks winning over events.

Written 2026-12-23 in the posture app repo, after reading both codebases. For a Claude Code session opened in the **Cadence** repo.

## Paste this to start

```text
Read ../postureapp/docs/cadence-handoff.md in full, then ../postureapp/CLAUDE.md and
../postureapp/docs/progress.md. (After the move, these are under mac/.)

We're bringing my macOS notch app into this repo as mac/ and showing my Cadence time blocks in it.
The two apps share my account and data, not code.

Start with the step I name, or Step 0 if I don't name one. Do one step, then stop so I can try it.
I do all git: never run a git command that changes anything. Give me the commands instead.
Code in the handoff is a sketch that was never run, so check it against the repo first. If the repo
and the handoff disagree, trust the repo and tell me.

First, tell me in a few lines what you'll do for this step and anything in the handoff that's
out of date.
```

## The idea

The posture app keeps a small island beside the MacBook notch. Today it shows minutes at the Mac this session. Cadence knows the plan: time blocks, plus Google Calendar. Together, the island can say how long is left in this block and what's next.

Why it's worth doing: on Dec 23, every Cadence block from that Monday through that morning was marked `missed`. The planning happens, but a block only counts if it's started in Cadence, which isn't in view when the block begins. The island always is.

### Decided with Ethan (2026-12-23)
- Combine them in the island. One repo, two apps, no shared code.
- Cadence blocks **and** Google Calendar events both show. Only Cadence blocks get a Start button.
- The pill beside the notch shows **one** number. Everything else is on hover.
- Session time always stays available on hover.
- The Mac app asks Cadence about once a minute, and counts down by itself in between.
- Camera, mouth and posture data never leave the Mac.
- The Electron overlay (`desktop/`) goes away in the end, once the island covers it.
- Finish the mouth nudge work first (`todo.md`). Posture can come after the move.

### Rules carried over from the posture app
- Swift 6, SwiftUI and AppKit, macOS 26, **no third-party libraries**. So no Supabase Swift package: use `URLSession`.
- Rules live in pure structs that take the time as an argument, with tests.
- Only `NudgeManager` decides whether the app may interrupt.
- The island **never takes keyboard focus**. So nothing in it can be typed into.
- The walk timer never depends on a camera, and now never on the network either.
- Hovering opens the island at once, and leaving closes it at once.
- Tests never show windows, turn on the camera, or use the network.

## Feature list

### First: see the plan (read-only)

| # | Feature | Pill | On hover |
| --- | --- | --- | --- |
| 1 | Time left in this block or event | `22m left` | LeetCode · until 2:30 |
| 2 | What's coming up, from 10 min before | `in 8m` | LeetCode at 2:00 |
| 3 | What's next while in a block | unchanged | Next: Dinner at 7:00 |
| 4 | Session time | `47m` when nothing is near | At your Mac for 47 min |
| 5 | Free time | unchanged | Free until 2:00 |
| 6 | Cadence unreachable or signed out | session time, like today | A quiet line saying so |

### Second: act on it

| # | Feature | Notes |
| --- | --- | --- |
| 7 | Start a block | The point of the project. One click on hover. |
| 8 | Block-start nudge | Drops down once when a block begins, with Start and Skip. Goes through `NudgeManager`, so calls hold it. |
| 9 | Live session timer | Counts the running Cadence task, and shows "Paused" |
| 10 | Pause, Resume, End | Same database writes as the overlay |
| 11 | Mark task done | Categories that sync to the Google Sheet need Full or Minimum, so two buttons |
| 12 | Hard stop | Drops down when time is up. Notes need typing, so its button opens Cadence. |

### Third: what only the combination can do

| # | Feature | Notes |
| --- | --- | --- |
| 13 | Walks at natural breaks | If the block or event ends within 5 min, the walk nudge waits for it |
| 14 | Walk during free time | If a break is due and nothing is on for 15 min, say so: "Free until 2:00. Good time to walk." |
| 15 | "Were you working on this?" | If you were at the Mac through a missed block, offer to log it (`/session/catch-up?planned=`) |
| 16 | Day at a glance | On hover: "2 of 4 blocks done" |
| 17 | Running over | Pill turns orange and counts up: `+6m` |
| 18 | Focus by category | Open-mouth nudges and walks per category, in Stats. Worked out on the Mac and never uploaded. |

### Not now
- Quick capture or notes in the island, which need typing. A button that opens Cadence is enough.
- Drawing the week in the island
- iPhone, or a widget
- Uploading Mac session time to Cadence. It would be useful, but it's a new kind of data leaving the Mac, so ask Ethan first.

### What the pill shows, first match wins
1. The walk nudge or camera nudge, as today
2. Live Cadence session: time left in its current task
3. Cadence block happening now
4. Google event happening now
5. Next block or event, if it starts within 10 minutes
6. Session minutes

If two things in the same group overlap, show the one that started last. Ignore all-day events and skipped blocks.

## The two apps today

### Posture app (`../postureapp`, remote `posture-check`)
A menu bar app: walk timer, open-mouth nudge from the camera, stats, and the island. Not sandboxed, bundle ID `com.ethan.postureapp`.

| File | What it does |
| --- | --- |
| `PostureApp/App/AppController.swift` | Ticks every 5 seconds and connects everything. `updateIsland(now:)` builds what the island shows, and `perform(_:)` handles its buttons. |
| `PostureApp/App/PostureAppMain.swift` | Creates the real parts and the windows |
| `PostureApp/Notch/IslandView.swift` | `IslandContent`, `IslandAction`, `IslandModel`, and the SwiftUI view (`compact`, `session`, `mouth`) |
| `PostureApp/Notch/IslandController.swift` | The window: when it opens, closes, and drops down. Also `Timing`. |
| `PostureApp/Notch/NotchGeometry.swift` | Sizes. `sides` is the room beside the notch, and `canvas` is the fixed drawing area. |
| `PostureApp/Nudges/NudgeManager.swift` | Calls, pauses, quiet times and spacing |
| `PostureApp/WalkTimer/WalkTimer.swift` | The walk rules, pure |
| `PostureApp/Log/` | SwiftData log in `~/Library/Application Support/PostureApp` |
| `PostureApp/UI/MenuBarMenu.swift` | The menu, and `MenuText` |
| `PostureAppTests/` | Swift Testing. Fakes for every part, including `IslandPresenting`. |

What the island is given now:

```swift
nonisolated struct IslandContent: Equatable {
    enum Activity { case counting, away, paused }
    enum Nudge: Equatable {
        case walk(snoozeMinutes: Int)
        case mouth(photo: Data?)
    }
    var minutes: Int          // at the Mac this session
    var activity: Activity
    var detail: String        // "Walk in 23 min"
    var nudge: Nudge?
}
nonisolated enum IslandAction { case walk, snooze, reset, togglePause, fixed, wrongCall, dismissMouth }
```

### Cadence (this repo)
Next.js 16, Supabase, on Vercel. Read `AGENTS.md` first: this Next.js version differs from what you may know.

| File | Why it matters here |
| --- | --- |
| `app/api/calendar/route.ts` | Signed-in user's Google and iCal events for a range. Signs in by **cookie only**. |
| `lib/google.ts` | `getConnection`, `accessToken`, `calendarEvents`. All-day, declined and "free" events are already handled. |
| `proxy.ts` | Sends anyone without a session cookie to `/login` |
| `supabase/week.sql` | `planned_sessions`: the time blocks |
| `supabase/schema.sql` | `sessions` and `session_blocks`: what actually ran |
| `lib/store.tsx` | All session logic, in the browser: `beginSession`, `pause`, `resume`, `endBlock`, `finishBlock`, `splitFor`, `blockTasks` |
| `lib/split.ts` | `computeSplit`, pure |
| `supabase/functions/cadence-mcp/server.ts` | `suggest_split` already does the split **on the server**, with the same context. Reuse this for Start. |
| `components/DesktopOverlay.tsx`, `desktop/` | The Electron overlay the island will replace |

Two different things are called a block. A `planned_sessions` row is a block on the Week page. A `session_blocks` row is one task's slice of a running session. In code, call them **planned** and **live**.

## Traps found while reading the code

1. **`proxy.ts` will redirect the Mac app to the login page.** It checks cookies, and the Mac app sends a token. Let the new API routes through, and have them check the token themselves and answer 401.
2. **The pill is too narrow.** Each side has 56 pt, less 12 of padding, so 44. `22m left` needs 54, and `in 8m` needs 35. Raising `NotchGeometry.sides` from 112 to 140 fits it, and covers 14 pt more menu bar on each side. From 100 minutes up, show `1h 42m` without "left". `NotchTests` checks the old width.
3. **Blocks made through Claude also exist in Google.** Hide the Google copy the way `app/(app)/week/page.tsx` does with `google_event_id` (search for `mirrored`), or they show twice.
4. **Swift's `.iso8601` date decoding rejects fractions of a second**, and JavaScript's `toISOString()` always writes them. Use a custom date strategy, and test both forms.
5. **Start can fail.** Cadence uses the tasks attached to the block, else the category's open tasks. With no open tasks it refuses, and the Start page also needs 15 minutes left. The island should say why, not show a dead button.
6. **Nothing on the server ends a live task.** The browser does it when time runs out (`endBlock("timer")`). Once the Electron overlay is gone, the Mac app has to. Write the moment it reached zero, as `endBlock` does, so two clients write the same value.
7. **The hard stop asks for a note** by default (`requireNotes`), and the island can't take typing. Open Cadence for it.
8. **"Missed" isn't always stored.** Without the reminder job, a past block is still `planned` in the database, and `displayStatus` in `lib/day.ts` works it out. Do the same.
9. **Supabase refresh tokens change on every use.** Save the new one to the Keychain each time, and never run two refreshes at once, or the app gets signed out.
10. **The island's SwiftUI view must never change size.** It's drawn on a fixed `canvas`, and the window crops it. Resizing the view while animating made it jump sideways. If anything grows, check it still fits the canvas. `everySizeFitsOnTheCanvas` tests this.

## Steps

### Step 0. Move the code (Ethan runs the git)

Ready when: the mouth work is settled, no other session is editing the posture app, and both repos have nothing uncommitted.

```bash
cd ~/Desktop/swe-projects/cadence
git status                       # must be clean
git subtree add --prefix=mac ../postureapp main
```

This keeps the posture app's history. `dorso/` stays behind because git ignores it there. Keep the old folder until the checks below pass.

Then Claude:
- [ ] Runs the build and tests from `mac/`: `xcodebuild -scheme PostureApp test`
- [ ] Runs `pnpm lint` and `pnpm build`, to check that `mac/` doesn't affect Next.js
- [ ] Fixes paths in `mac/CLAUDE.md`, mentions `mac/` in the root README, and leaves the generated part of `AGENTS.md` alone
- [ ] Changes the privacy rule in `mac/CLAUDE.md` to: *"Schedule information comes from Cadence, and starting or changing a session goes back. Camera, mouth, posture and presence data never leave the Mac."*

Leave the bundle ID and app name alone. They're tied to the saved log, the settings and the camera permission. Electron already builds an app called `Cadence.app`, so rename only after that's gone.

Optional: stop Vercel from deploying when only `mac/` changed. Under the project's Ignored Build Step, `git diff --quiet HEAD^ HEAD -- . ':(exclude)mac'` skips the build when nothing else changed. It only looks at the last commit of a push.

### Step 1. `GET /api/agenda` in Cadence

One answer with everything from now to 24 hours ahead. The Mac app decides what's current, so a slow or missed request doesn't freeze the countdown.

```jsonc
{
  "items": [
    {
      "id": "…",
      "kind": "planned",              // or "event"
      "title": "LeetCode",            // label, else the category's name
      "starts_at": "2026-12-23T22:00:00.000Z",
      "ends_at": "2026-12-23T22:30:00.000Z",
      "status": "planned",            // planned blocks only
      "can_start": true,              // planned blocks only
      "cannot_start_reason": null     // such as "No open tasks in LeetCode"
    }
  ],
  "live": {                           // null when nothing is running
    "session_id": "…", "block_id": "…",
    "title": "LeetCode (30 min)", "category": "LeetCode",
    "planned_minutes": 30, "spent_seconds": 240,
    "resumed_at": "2026-12-23T22:04:00.000Z",   // null while paused
    "index": 0, "count": 1,
    "phase": "run"                    // or "switch", waiting at the hard stop
  },
  "calendar_error": null              // blocks still come back when Google fails
}
```

Time left in a live task is `planned_minutes * 60 - spent_seconds - (now - resumed_at)`, the same as `elapsedSeconds` in `lib/store.tsx`.

Signing in with a token (sketch):

```ts
// lib/supabase/bearer.ts
import { createClient } from "@supabase/supabase-js";
import { SUPABASE_KEY, SUPABASE_URL } from "./client";

/** For the Mac app, which sends its access token instead of cookies. RLS still limits it to that user's rows. */
export async function bearerClient(request: Request) {
  const token = request.headers.get("authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) return null;
  const supabase = createClient(SUPABASE_URL, SUPABASE_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await supabase.auth.getClaims(token);
  return error || !data?.claims ? null : supabase;
}
```

- [ ] Move the event loading out of `app/api/calendar/route.ts` into a function both routes call
- [ ] Let `/api/agenda` through in `proxy.ts`, and nothing broader
- [ ] Send titles and times only, as `/api/calendar` does
- [ ] Put the merging in a pure function in `lib/` and test it: mirrored events, skipped blocks, all-day events, a block crossing midnight, Google failing
- [ ] The current test script only covers `supabase/functions/`, so widen it if the tests live in `lib/`

**Try it:** `curl` with a real token returns today's blocks and events. Without one it's a 401, not a redirect.

### Step 2. Sign in and fetch, on the Mac

New folder `mac/PostureApp/Schedule/`:

| File | What it does |
| --- | --- |
| `Agenda.swift` | Pure. The decoded answer, and what's current, next or free at a given time. |
| `CadenceClient.swift` | `protocol AgendaSource`, and the real one with `URLSession` |
| `CadenceAccount.swift` | Sign in, refresh, sign out. Tokens in the Keychain. |
| `SignInView.swift` | A normal window, opened from the menu, like Stats |

```swift
nonisolated struct Agenda: Equatable, Sendable {
    struct Item: Equatable, Identifiable, Sendable {
        enum Kind: String, Sendable { case planned, event }
        var id: String
        var kind: Kind
        var title: String
        var start: Date
        var end: Date
        var canStart = false
    }
    enum Focus: Equatable {
        case live(title: String, left: TimeInterval, isPaused: Bool)
        case current(Item, left: TimeInterval)
        case upcoming(Item, startsIn: TimeInterval)
        case none
    }
    static let upcomingWindow: TimeInterval = 10 * 60

    var items: [Item]

    /// What the pill is about. Planned blocks beat events, then the latest start wins.
    func focus(now: Date) -> Focus { … }
    /// The next thing to start, for the hover view.
    func next(after now: Date) -> Item? { … }
    /// When the next thing starts, if nothing is on now.
    func freeUntil(now: Date) -> Date? { … }
}
```

- Sign in with the same email and password as the web app: `POST {SUPABASE_URL}/auth/v1/token?grant_type=password`, with the publishable key in the `apikey` header. Refresh with `grant_type=refresh_token`. The password is never saved.
- Fetch every 60 seconds while you're at the Mac, plus once on return and after any action. Not from the 5-second tick itself: the tick reads the last answer.
- Keep the last good answer if a fetch fails. After 15 minutes without one, stop trusting blocks and go back to session time.
- Signed out, offline or broken: the app works exactly as it does today.

**Try it:** sign in, quit, reopen, and you're still signed in. Turn off Wi-Fi, and the countdown keeps going.

### Step 3. Show it in the island

Features 1 to 6. Add to `IslandContent` rather than replacing it:

```swift
/// What Cadence says is on, already worded. Nil shows session time, as before.
var schedule: Schedule?

struct Schedule: Equatable {
    var pill: String?     // "22m left", "in 8m", nil to keep session time
    var title: String     // "LeetCode"
    var detail: String    // "Until 2:30 · Next: Dinner at 7:00"
}
```

- [ ] Fill it in `AppController.updateIsland(now:)`. Keep the wording in one place, like `MenuText`.
- [ ] Widen the pill (trap 2)
- [ ] Hover shows the schedule, session time, and the walk status. Lay it out so nothing is cut off at 520 pt wide, and check it with the offscreen render test.
- [ ] VoiceOver label includes the schedule
- [ ] A menu toggle: "Show Cadence in the notch"

**Stop here for a few days.** Ethan uses it before anything else is built.

### Step 4. Start, pause and end

Features 7 to 12, and new API routes with the same token check:

| Route | Does |
| --- | --- |
| `POST /api/session/start` `{ planned_id }` | What `beginSession` does, on the server: refuse if a session is open, pick tasks, split, insert `sessions` and `session_blocks`, and mark the planned row `started` with its `session_id` and `plan` |
| `POST /api/session/live` `{ block_id, action }` | `pause`, `resume`, `end` |

- [ ] Move the split context out of `suggest_split` so it can be shared, rather than writing a third copy
- [ ] The insert into two tables isn't atomic in the browser today. On the server, use a Postgres function, or clean up if the second insert fails.
- [ ] A double click must not start two sessions
- [ ] The web app hears about it through Supabase Realtime, so an open Cadence tab should update by itself. Check that it does.
- [ ] The block-start nudge goes through `NudgeManager`, appears once per block, and never during a call
- [ ] The Mac app ends a live task when its time runs out (trap 6)

### Step 5. The combination

Features 13 to 18, one at a time. Start with 13. The wait belongs in `NudgeManager`, is at most 5 minutes, and happens once per walk, so back-to-back blocks can't put off a walk forever.

### Step 6. Retire the Electron overlay

Once Ethan hasn't opened it for a week. Remove `desktop/`, `/overlay`, `DesktopOverlay.tsx`, the `desktop` scripts and the README section. List anything it did that the island doesn't, and check with Ethan first.

## Open questions for Ethan

1. Should a planned block that's happening but **not started** look different, such as a grey pill until you click Start? (Suggested: yes. Otherwise the island hides the very thing it's meant to fix.)
2. When a Google event and an unstarted Cadence block overlap, is the block the right one to show? (Assumed: yes.)
3. Should events from every calendar show, or only some? (Assumed: those switched on in Cadence's settings.)

## Check before relying on this

- Nothing here has been built. The code blocks are sketches.
- Which SQL files have been run on the live Supabase project wasn't checked, including `google.sql` and the reminder job.
- Cadence had other branches when this was written. Make sure `main` is the right one to build on.
- The posture app was still changing on Dec 23, so its `docs/progress.md` wins where it differs.
