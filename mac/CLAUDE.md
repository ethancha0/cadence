# Posture App

A native macOS menu bar app that nudges you about tech neck, an open mouth, and taking walks. Everything stays on the Mac.

- Design: `docs/plan.md` (the original plan). Status and changes to the plan: `docs/progress.md`, which wins where they differ.
- What's left: `docs/todo.md`. Combining with Cadence: `docs/cadence-handoff.md`.
- Build one step of the plan's build order at a time, then stop for Ethan to try it. Ethan does all git.
- `dorso/` is a separate open-source clone (MIT) kept for reference. Don't edit it, and keep its notice if you copy code.

## Commands
- Build: `xcodebuild -scheme PostureApp -configuration Debug build`
- Test: `xcodebuild -scheme PostureApp test`
- Logs: `/usr/bin/log stream --level info --predicate 'subsystem == "com.ethan.postureapp"'`

## Structure
- Swift 6, SwiftUI and AppKit, macOS 26, no third-party libraries. Folders are synced: new files join their target automatically.
- `App/AppController` ticks every 5 seconds and connects the parts. Rules live in pure structs (`WalkTimer`, `NudgeManager`, `CameraNoticePolicy`) that take the time as an argument.
- Only `NudgeManager` decides whether the app may interrupt.
- The walk timer must never depend on a camera.
- Nudges come out of the notch and never take keyboard focus. No full-screen takeovers, except the dimmed countdown after Ethan clicks Walk (Ethan, 2026-12-23).
- Never turn on the camera from a test or a check. In the app it runs while the camera test window is open, or while the mouth watch is on and someone is at the Mac.
- Tests must not show windows: use a fake `IslandPresenting`, or render offscreen.
