# Mobile app and notifications · design handoff

A React Native port of Cadence, plus a notification system built for a phone: reminders you can act on without opening the app, a live session on the lock screen, and a hard stop you can answer from the notification.

**Design:** the "Cadence Mobile — React Native" canvas (private: https://claude.ai/artifact/5JxbmGbToAnwJB4kmsD19u). It uses the same Classical system as the web app: Cormorant Garamond headings, Lora body, gold accent (`#b68235`; `#7d5411` for small text and filled buttons), the `--cal-*` calendar colours, and the dark hard stop. The demo data is the same too.

**Status:** design only. Nothing here is built yet.

## Frames

| Row | Artboard | What it specifies |
| --- | --- | --- |
| App | 01 Today | Replaces `/` as the home tab. The next planned session with its split, Start now / Edit plan, the reminder times it will get, and the rest of today. Bell opens the inbox. |
| | 02 Plan | `/` on a phone: length chips, the split with ±5 min steppers, last Δ inline, sticky **Begin · hard stop 2:55**. |
| | 03 Live block | `/session`: ribbon, 96 px timer, Pause / Task done / End early as 56 px targets, last time's notes, quick note docked at the bottom. |
| | 04 Hard stop | `SwitchOverlay` on a phone: overtime counter, done yes/not yet, pro/delta prefilled from quick notes, up next with its Δ. |
| | 05 Week | `/week` as a day pager: Mon–Sun strip, one day's timeline (40 px/h), translucent gold timeblocks over calendar events, now-line. Long-press empty time to add, drag to move. |
| | 06 Tasks, 07 Notes | Grouped by category with weekly-goal bars; notes with pinned lines on top. |
| Lock screen | N1–N5 | The messages of one day as they look on the lock screen: heads-up (expanded), nudge, live session, hard stop with inline reply, evening digest. |
| In the app | N6–N11 | Permission prompt before the OS asks, inbox, Settings → Notifications, the reminder ladder editor, and the catch-up and skip sheets that the actions open. |
| Map | System map | Every message with its level, actions, thread and sender, plus the routing rules. The table below is the same. |

Tabs: Today · Week · Tasks · Notes. Settings is reached from the inbox (sliders icon) and stays one screen per section, like the web page.

## Messages

| Message | When | Level | Actions | Thread | Sent from |
| --- | --- | --- | --- | --- | --- |
| Heads-up | start − 5 min (2/5/10/15) | active | Start now · Swap a task · Skip | `session:{id}` | server |
| Start | start | time-sensitive | Start now · In 5 min | `session:{id}`, replaces heads-up | server |
| Already working? | start + 10, only if nothing runs | time-sensitive | I'm on it · Start now · Skip… | `session:{id}`, replaces start | server |
| Last call (opt-in) | halfway, still nothing | active | same | `session:{id}` | server |
| Live session | whole session | live (updates in place) | Pause · Quick note | `live:{session}` | device |
| Two minutes left | block end − 2 | passive, haptic only | none | `block:{id}` | device |
| Hard stop | block end | time-sensitive | Done · Not yet · 5 more min · reply + / Δ | `block:{id}`, replaces 2-min | device |
| Over by 5 | 5 min after "5 more min" | time-sensitive | same as hard stop, once | `block:{id}` | device |
| Recap | wind-down, if anything was planned | passive | Read today's notes · Plan tomorrow | `digest:{date}` | server |
| Deadline, no time planned | in the recap, due ≤ 3 days | passive | Block {first free slot} | `digest:{date}` | server |
| Weekly goal behind | Thursday and Sunday recaps | passive | Add a block | `digest:{date}` | server |

"Time-sensitive" is iOS's interruption level that gets through Focus (needs the Time Sensitive Notifications entitlement); on Android it maps to a high-importance channel. Only the start, the nudge and the hard stop (with its one overtime follow-up) use it.

## Routing rules

1. **One place rings.** If a Cadence window (Mac overlay, browser tab or the app in the foreground) checked in during the last 60 s, it shows the alert and the phone stays silent. Otherwise phone push. Discord only when the user picked it (Settings: Phone / Discord / Both) or the phone has no push token.
2. **One message per thread.** Each step replaces the last (iOS `threadIdentifier` + same request id, Android notification tag), so the lock screen never holds stale reminders.
3. **Self-cancelling.** Starting, catching up or skipping on any device sends a silent push that removes delivered notifications in that thread on every device.
4. **Inside its window or not at all.** Same windows as `cadence_reminder_tick()` today; a message that misses its window is written to the inbox only.
5. **A budget.** At most 6 audible alerts a day. Quiet hours are `wind_down` → `day_start` from `day_settings`. Over the budget or inside quiet hours, a message goes to the inbox and the digest instead.
6. **Answers count wherever given.** The lock-screen reply saves the same note as the hard-stop form (`finishBlock`). "Not yet" with no note leaves the note owed: an inbox item, and the next open of the app shows the hard-stop form for that block.

## Building it

Suggested stack: Expo (dev client, not Expo Go, because of the native pieces), `expo-notifications` for local scheduling, categories and text-input actions, Expo Push for delivery to APNs and FCM.

- **Outbox.** Add a `notifications` table: `id, user_id, key (unique, e.g. session:{id}:start), kind, payload jsonb, not_before, not_after, sent_at, channel, acted_at, action`. `cadence_reminder_tick()` inserts rows here instead of calling `cadence_post` directly. The `*_sent_at` columns on `planned_sessions` can stay as the dedupe guard. The inbox screen reads this table.
- **Devices.** A `devices` table: `user_id, push_token, platform, last_seen_at`. The app, the web app and the desktop overlay update `last_seen_at` every 30 s while in front; that is rule 1's heartbeat.
- **Sender.** A Supabase Edge Function, run by `pg_net` from the tick (or by cron every minute), drains unsent rows: apply the routing rules, then call Expo Push or the existing Discord webhook. Keep `cadence_post`'s escaping and `allowed_mentions` for Discord.
- **In-session alerts** are scheduled on the device at block start (2-min, hard stop) and rescheduled on pause or resume. They must not depend on the network: the timer is wall-clock (`resumed_at` + `spent_seconds`), so the trigger time is known when the block starts.
- **Live session:** iOS Live Activity through a small native module (ActivityKit has no Expo API); Android ongoing notification with a chronometer. Update it on pause, resume and block change only; the countdown renders itself.
- **Actions** call the same store functions as the app: `beginSession`, `beginSession(…, { planned, startedAt })` for catch-up, the skip patch, `finishBlock`. Background actions (Done, Not yet, reply) run without opening the app; Start now and Skip… open it on the right sheet.
- **Reuse from the web app:** `lib/split.ts`, `lib/week.ts`, `lib/day.ts`, `lib/format.ts` and the types are pure and can be shared as-is. `lib/store.tsx` and `lib/backend.ts` need their localStorage parts swapped for AsyncStorage; the Supabase backend is unchanged.

## Open questions

- Whether "In 5 min" on the start message moves the session (and its hard stop) or only snoozes the reminder. The frames assume it only snoozes.
- Whether the desktop overlay should also count as "in front" when it is faded at rest, or only when hovered.
- Android: whether the hard-stop alert should be a full-screen intent (needs a permission on Android 14+) or a heads-up notification.
