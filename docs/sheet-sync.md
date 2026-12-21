# Google Sheet sync · handoff

Cadence writes to the Tasks tab of the accountability Sheet without being asked: finished blocks, done tasks and skips become rows, so the Overview heatmap fills in. Setup is in the README ("Sync to your Google Sheet"). This file covers the design and how to verify it.

## Decisions

- **One row per goal per day, not per block.** Overview's Streak and "This week" are `COUNTIFS(… Tasks!L:L, ">=6")`, so they count rows. Three LeetCode blocks in one session as three rows would read as 3 of 6 weekly sessions. The row's key is `cadence:<YYYY-MM-DD>:<Goal>`, kept in a note on its H cell. Notes travel with the cell when the Sheet is sorted, and nothing reads them.
- **A ticked task says Full or Minimum.** A ticked task has no minutes, so on its own it could only ever log Minimum. Ticking a task in a synced category now asks *Finished · Full* or *Did part · Minimum* (`components/DoneChoice.tsx`, stored in `tasks.done_full`); a day with a task ticked as finished is Full whatever its minutes. Both answers mark the task done. The hard stop's "Yes, it's done" counts as finished, and "Not yet" leaves the minutes to decide. The app writes `done_full` only when it changes and falls back to writing without it if the column is missing, so ticking keeps working before the SQL is re-run.
- **Placement:** the row with the key, else that date's **Planned** row for the goal (Cadence takes it over and keeps its Task and Time block if it has none of its own), else the first row from 2 down whose A–H are blank, else a new row past the end.
- **Status:** Full when the day's minutes ≥ the smallest `sheet_full_minutes` among the categories mapped to that goal; Minimum for ≥ 2 minutes or a done task; Skipped (Reason = `skip_reason`) when a skip is all there is. Blocks under 2 minutes alone write nothing, because Minimum keeps the streak. `0` makes any logged day Full; `null` means Cadence only ever writes Minimum.
- **Minutes** = round(Σ `spent_seconds` / 60) of ended blocks that started that local day. **Date** = the user's local date (`day_settings.timezone`), written as the date serial that typing `12/21/2026` stores.
- **Never written:** columns I–L. Missed (the Sheet derives it from Skipped with no reason, and check-ins log it).
- **Service account, not OAuth.** The Google OAuth in `lib/google.ts` is a read-only Calendar grant tied to a browser sign-in. A service account works from the server with no consent screen or refresh token, and it reaches only the Sheet you share with it.
- **One writer at a time.** Two events a second apart would otherwise both see the same first empty row. `sheet_sync_lease` is a lease (`cadence_sheet_begin` / `next` / `done` / `end`). A run that finds it taken returns `{busy: true}`, and the run holding it loops until nothing is due, so it writes those days too.
- **Changed while it was being written:** `cadence_sheet_done` only clears `dirty_at` if it still equals the version the worker read. Otherwise the newer state is written on the next loop.

## Flow

```
tasks / session_blocks / planned_sessions ──trigger──▶ sheet_sync (user, goal, day) dirty ──pg_net──▶ sheet-sync Edge Function
                                                                ▲                                            │ lease, cadence_sheet_next
                                                 cron every 5 min (retries, backoff)                         ▼
                                                                                         read Tasks!A1:H + Goals!A2:A10, place, batchUpdate
```

Triggers: a block's `ended_at` set (and later `spent_seconds` changes, since `finishBlock` adds overtime after the hard stop); a task's `done_at` set or cleared; a planned session's status changing to or from `skipped`, or its reason changing. Un-doing a task recomputes the day. If nothing is left to log, the existing row is left as it is.

## What was verified (in the build session)

- **SQL** on a local Postgres 16 with stand-ins for `auth`, `net`, `cron` and `vault`, run after `schema.sql`, `tasks.sql`, `day-rail.sql`, `week.sql` and `google.sql`, and run twice. Checked: aggregation across two categories mapped to one goal (Minimum → Full at 50 min), threshold 0 with a done task, unmapped categories, a 1-minute block, an 11:50 PM block landing on its local date, skip reason and window, AM/PM across noon, the lease, re-dirty during a write, failure backoff, backfill, the cron retry, and no ping without Vault secrets. An `authenticated` user is denied `cadence_sheet_begin`, `cadence_sheet_day` and `cadence_sheet_kick`, and denied inserts into `sheet_sync`. Each user sees only their own rows.
- **Edge Function** run under Deno 2.9, with its Supabase RPCs routed to that Postgres and Google faked as an in-memory copy of the real Sheet's layout (header, one Planned row, the real Goals list). Checked: a wrong secret gets 401; the Planned row is taken over; new rows are added; a goal not in Goals is refused and shown; a second block updates the same row; re-sending every day creates no duplicates.
- **Real Sheet:** the function's exact first `batchUpdate` was replayed on "Accountability tracker" (row 2: Mon Dec 21 · LeetCode · Two Sum · 1:30–1:50 PM · Minimum · 20 · Cadence + note). Week of = Dec 21, Counts = 1, Effective status = Minimum, Day rank = 6, and Overview's LeetCode streak went to 1. The API accepted `Cadence` despite H's strict dropdown. The row was then cleared, note included, and the streak went back to 0.
- `npm test` (row placement, request shape, JWT signing checked against the public key), `deno check`, `npm run lint`, `npm run build`, and demo mode in a browser (Settings shows the section disabled; no console errors).

**Not verified:** a deployed function on a real Supabase project, a real service-account token exchange, and the Settings section in Supabase mode in a browser. That's the manual test below.

## Manual end-to-end test (real project)

Do this once after the README setup. Use one throwaway category so the Sheet gets exactly one test row.

1. Settings → Google Sheet: paste the Sheet link → Save. Add a category "Sync test" on Tasks, map it to `LeetCode`, Full at `1`.
2. Add a task "Sync test" in it. Start a 10-minute session with only that task; after ~2 minutes press *End early* and finish the block.
3. Within ~10 s: a row on Tasks with today's date, LeetCode, "Sync test", the time block, Full, the minutes, Cadence, and a note on H starting `cadence:`. Settings says "Last written just now". In SQL: `select * from sheet_sync;` shows it clean, with `sheet_row` set.
4. Mark the task done → the same row's Task becomes "Sync test (done)" (no second row).
5. Idempotency: `update sheet_sync set dirty_at = now(), next_try_at = now(), attempts = 0;` then `select cadence_sheet_retry();` → the row is rewritten in place. Still one row.
6. Failure path: unshare the Sheet from the service account, end another short block → Settings shows "No access to the Sheet: share it with …". Share it again → the cron writes it within 5 min.
7. Planned row: type a row for tomorrow (Date, `Bass`, Status `Planned`), map a category to Bass, and tomorrow log a block in it. That row changes instead of a new one appearing.
8. Skip: open `/session/skip?planned=<id>` for a Week block in a mapped category → Skipped with the reason.
9. Clean up: delete the test rows in the Sheet, set "Sync test" back to no goal and archive it, and `delete from sheet_sync where goal = 'LeetCode' and day = current_date;`.

If nothing arrives: Edge Functions → sheet-sync → Logs (a 401 there means the Vault secret and `CADENCE_SYNC_SECRET` differ), and `select * from net._http_response order by created desc limit 5;` for the ping's status.

## Known limits

- The Sheet can't be locked. If a check-in writes the same empty row in the same second as Cadence, one overwrites the other. Cadence's row comes back on the next write for that day; a check-in row would need re-entering.
- Changing a category's goal or threshold doesn't rewrite past days. Use **Sync the last 7 days** (up to 60 via `select cadence_sheet_backfill(60);`). Rows written under the old goal stay.
- Deleting a block or a task doesn't remove its minutes or title from a row already written.
