# Posture App

A native macOS menu bar app that nudges you about tech neck, an open mouth, and taking walks, and shows your calendar beside the notch. It lives in the Cadence repo and shares Cadence's account and data, not its code.

Your schedule comes from Cadence, and only the sign-in goes back. Camera, mouth, posture and presence data never leave the Mac.

- Design: `docs/plan.md` (the original plan). Status and changes to the plan: `docs/progress.md`, which wins where they differ.
- What's left: `docs/todo.md`. Combining with Cadence: `docs/cadence-handoff.md`.
- Build one step of the plan's build order at a time, then stop for Ethan to try it. Ethan does all git.
- `dorso/` is a separate open-source clone (MIT) kept for reference. Don't edit it, and keep its notice if you copy code.

## Commands
Run these from `mac/`. `.github/workflows/mac.yml` builds and tests on a Mac runner too.
- Build: `xcodebuild -scheme PostureApp -configuration Debug build`
- Test: `xcodebuild -scheme PostureApp test`
- Logs: `/usr/bin/log stream --level info --predicate 'subsystem == "com.ethan.postureapp"'`

## Structure
- Swift 6, SwiftUI and AppKit, macOS 26, no third-party libraries. Folders are synced: new files join their target automatically.
- `App/AppController` ticks every 5 seconds and connects the parts. Rules live in pure structs (`WalkTimer`, `NudgeManager`, `CameraNoticePolicy`) that take the time as an argument.
- `Schedule/` reads `GET /api/agenda` (`app/api/agenda/route.ts`) once a minute and counts down by itself. `Agenda`, `AgendaFeed` and `ScheduleText` are pure; `CadenceAccount` is the only code that uses the network.
- Only `NudgeManager` decides whether the app may interrupt.
- The walk timer must never depend on a camera or the network.
- Nudges come out of the notch and never take keyboard focus. No full-screen takeovers, except the dimmed countdown after Ethan clicks Walk (Ethan, 2026-12-23).
- Never turn on the camera from a test or a check. In the app it runs while the camera test window is open, or while the mouth watch is on and someone is at the Mac.
- Tests must not show windows, use the network or touch the Keychain: use a fake `IslandPresenting`, `WebSending` and `MemoryVault`, or render offscreen.
