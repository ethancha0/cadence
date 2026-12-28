# Cadence

<img width="1078" height="925" alt="image" src="https://github.com/user-attachments/assets/af6e8fbe-4f86-475c-82f5-1954a73ad676" />



Spread one work session across several commitments instead of sinking it all into the first task. Pick tasks, set a length, read your notes from last time, take the suggested split, and work in timed blocks with a hard stop. Each hard stop asks for a pro or delta, and those notes come back the next time you pick a task from that category.

Built with Next.js 16 (App Router), TypeScript, and Supabase (Postgres, Auth, RLS).

## Run it locally

```bash
pnpm install
pnpm dev        # http://localhost:3000
```

Cadence uses [pnpm](https://pnpm.io) (the version is pinned in `package.json`). If you don't have it, `corepack enable` sets it up, or `npm install -g pnpm`.

Without Supabase env vars, Cadence runs in **local demo mode**. Your data lives in this browser's localStorage, preloaded with sample data, and there's no sign-in. Use Settings → *Reset demo data* to start over.

## Connect Supabase

1. Create a project at [supabase.com](https://supabase.com) (free tier is enough).
2. In **SQL Editor**, run [`supabase/schema.sql`](supabase/schema.sql). It creates the tables, row-level security (each user sees only their own rows), and the `category_stats` view. Then run [`supabase/week.sql`](supabase/week.sql) for the Week page (safe to re-run; existing projects only need this one).
3. Copy `.env.example` to `.env.local` and fill in **Project Settings → API**: the project URL and the publishable (or anon) key.
4. **Authentication → URL Configuration**: set *Site URL* to your app's origin (`http://localhost:3000` locally, your Vercel/Netlify URL in production) and add `<origin>/auth/callback` to *Redirect URLs*. Sign-up confirmation and password-reset emails land there.
5. Restart `pnpm dev`, go to `/signup`, and create your account.
6. Optional, since it's just you: **Authentication → Providers → Email** → turn off *Allow new users to sign up*.

New accounts start empty, so add your categories at the bottom of the **Tasks** page, with a weekly goal for each if you want the Week page to track one.

### Calendars on the Week page

**Connect Google Calendar (recommended).** Settings → Calendars → *Connect Google Calendar* imports every calendar in your Google account, each with an on/off switch and a colour. Calendars you add to Google later show up on their own the next time you open Week or Settings. Cadence asks to read your calendar list and to read and add events. It adds an event when you confirm one from quick capture on the Tasks page, or when you or Claude plan a block that belongs there. It moves an event only along with its block, and never deletes one. One-time setup:

1. In [Google Cloud Console](https://console.cloud.google.com), create a project (or pick one), then **APIs & Services → Library → Google Calendar API → Enable**.
2. **Google Auth Platform** (the OAuth consent screen): *Branding*: app name "Cadence" and your email. *Audience*: External, and add your Google address under *Test users*. *Data Access → Add or remove scopes*: add `.../auth/calendar.calendarlist.readonly` and `.../auth/calendar.events`. (If you set this up before quick capture with `calendar.events.readonly`, add `calendar.events` here, then click **Reconnect** in Cadence's Settings → Calendars.)
3. *Audience → Publish app*. If Google asks for a privacy policy, put `<your deployed origin>/privacy` under *Branding* first. While the app is in *Testing*, Google expires its sign-ins after 7 days and you'd have to reconnect every week. Publishing without verification is fine for personal use: Google shows a "Google hasn't verified this app" screen when you connect, and you continue through *Advanced → Go to Cadence*.
4. *Clients → Create client → Web application*. Under **Authorized redirect URIs** add `http://localhost:3000/api/google/callback`, plus `https://<your production origin>/api/google/callback` once you deploy.
5. Put the client ID and secret in `.env.local` as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` (server-only: no `NEXT_PUBLIC_`), and in your host's environment variables when you deploy.
6. Run [`supabase/google.sql`](supabase/google.sql) in the Supabase SQL editor, restart `pnpm dev`, and click *Connect Google Calendar*.

**Take your timeblocks from Google Calendar.** In Settings → Calendars, set *Timeblocks come from* to a calendar you use only for timeblocks. Cadence then follows it: add, move, resize or delete an event there, and reminders, text answers, the check-in and the Plan page know within a minute, or right away when you text. The Week page goes away, since that calendar is your week.

- **Category:** a title Cadence has seen before keeps its category. Otherwise it's the category whose full name is in the title, so "Bass practice" is Bass. An event that names none still gets reminders, but can't be started until its title does.
- **Both ways:** moving, adding or shortening a block by text or through Claude changes the event. If Google doesn't take the change, it's undone and you're told. Skipping or dropping a block leaves the event where it is.
- **On record:** started and skipped blocks, and anything before today, stay as they happened. A block you missed today and move to later is planned again. Deleting today's event deletes its miss.
- All-day events are ignored, and so are your other calendars. The next 14 days are read.
- When you switch this on, blocks planned in Cadence from today on are replaced by what's in the calendar.

It needs [text reminders](#text-reminders) set up, since the `cadence-text` function does the reading, with `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` among its secrets.

**Or paste an iCal address.** Without the Google setup, the same Settings section takes secret iCal addresses. In Google Calendar on the web: **Settings → *your calendar* → Integrate calendar → Secret address in iCal format**. Paste it into Cadence's **Settings → Calendars** and pick a colour. Repeat for each calendar. Cadence only reads these feeds (through `/api/calendar`, which only fetches `calendar.google.com` iCal addresses) and never writes to your calendar. Anyone with a secret address can read that calendar, so treat it like a password. In demo mode the Week page shows a sample timetable instead.

### Sync to your Google Sheet

Cadence can fill in the Tasks tab of your accountability Sheet by itself. When a block ends, a task is marked done, or you skip a planned session from a reminder, it writes **one row per goal per day** to columns A–H (Date, Goal, Task, Time block, Status, Reason, Minutes, Logged by = `Cadence`), never the formula columns I–L. If the day already has a **Planned** row for that goal, Cadence takes it over instead of adding another. Later blocks the same day update the same row: minutes add up, and the status becomes Full once the day reaches the category's threshold. It's one row per goal and day, not per block, because the Sheet's streak and "this week" counts count rows.

Status is **Full** when the day's minutes reach the category's *Full at* minutes or you tick a task as finished, **Minimum** for 2 minutes or more (or a task ticked as partly done), and **Skipped** (with your reason) when the only thing that day was a skip. Each row carries a note on its *Logged by* cell (`cadence:2026-12-21:LeetCode`). That note is how Cadence finds the row again, so a retry never duplicates it. Leave it there.

It runs entirely server-side, so it works with Cadence closed: Postgres triggers queue the day, `pg_net` pings the `sheet-sync` Edge Function, and the function writes with a Google **service account** you share the Sheet with. That's simpler than another OAuth grant: there's no consent screen, no refresh token to expire, and the account can reach only the files you share with it. A cron job retries anything that failed every 5 minutes.

One-time setup:

1. **SQL.** Run [`supabase/sheet-sync.sql`](supabase/sheet-sync.sql) in the SQL editor (after `schema.sql` and `week.sql`; safe to re-run). If `create extension` is refused, enable **pg_cron** and **pg_net** under Database → Extensions first.
2. **Service account.** In [Google Cloud Console](https://console.cloud.google.com) (the Calendar project is fine):
   - **APIs & Services → Library → Google Sheets API → Enable.**
   - **IAM & Admin → Service Accounts → Create service account**, named e.g. `cadence-sheet-sync`. It needs no roles and no user access: skip those steps.
   - Open it → **Keys → Add key → Create new key → JSON**. A `.json` file downloads. It's a password: don't commit it. (If Google says key creation is disabled, your organization blocks it. Use a personal Google account's project.)
3. **Share the Sheet with it.** Open the Sheet → **Share** → paste the service account's email (`client_email` in the JSON, `…@….iam.gserviceaccount.com`) → **Editor** → untick *Notify people* → Share.
4. **Deploy the Edge Function** from the repo root, with the [Supabase CLI](https://supabase.com/docs/guides/cli) (`npx supabase` works without installing it):

   ```bash
   npx supabase login
   ```

   ```bash
   npx supabase link --project-ref <your-project-ref>
   ```

   ```bash
   openssl rand -hex 32
   ```

   ```bash
   npx supabase secrets set CADENCE_SYNC_SECRET=<the value from openssl> GOOGLE_SERVICE_ACCOUNT_JSON="$(cat path/to/key.json)"
   ```

   ```bash
   npx supabase functions deploy sheet-sync --no-verify-jwt
   ```

   `--no-verify-jwt` is needed because Postgres calls the function, not a signed-in browser. The function checks `CADENCE_SYNC_SECRET` instead and does nothing without it.
5. **Tell Postgres where the function is.** In the SQL editor, with your project ref and the same secret:

   ```sql
   select vault.create_secret('https://<your-project-ref>.supabase.co/functions/v1/sheet-sync', 'cadence_sheet_sync_url');
   select vault.create_secret('<the value from openssl>', 'cadence_sheet_sync_secret');
   ```

   (To change one later: `select vault.update_secret((select id from vault.secrets where name = 'cadence_sheet_sync_secret'), '<new value>');`)
6. **In Cadence: Settings → Google Sheet.** Paste the Sheet's link and Save. For each category, type the **Goal** it logs to, exactly as it's spelled in the Sheet's Goals tab (`Goals!A2:A10`), and the **Full at** minutes (e.g. LeetCode 45, Bass 30, Resume & portfolio 60; `0` for goals where finishing the task is the Full session, like Gym). Categories with no goal aren't synced. **Sync the last 7 days** writes days from before you set this up.
7. **Optional:** the Sheet's *Logged by* dropdown only lists Check-in and Manual. The API accepts `Cadence` anyway, but Sheets may flag those cells as invalid. To clear it, select column H of Tasks → **Data → Data validation** → add `Cadence` to the list.

**Your texts in the Sheet (optional).** Run [`supabase/text-log.sql`](supabase/text-log.sql) after `text-reminders.sql`, deploy `sheet-sync` again, and tick *Copy my texts to a Texts tab* in Settings → Google Sheet. Every text, yours and Cadence's, becomes a row: date, time, type, category, message, and for a reply, which text it answers and how many minutes it took. The first run copies all the texts so far, and new ones follow within about 5 minutes. Leave the *Id* column alone: it's how a text isn't added twice.

**Full or Minimum when you tick a task.** In a category that syncs, ticking a task asks *Finished · Full* or *Did part · Minimum* (Esc cancels); categories that don't sync tick straight away. The hard stop's "Yes, it's done" counts as finished. Through the Claude connector, `complete_task` and `add_task` take `level: "full"` or `"minimum"` (`complete_task` still accepts the older `full: true`/`false`). Tasks ticked before this existed stay Minimum unless their minutes reach *Full at*. Projects set up earlier need [`supabase/sheet-sync.sql`](supabase/sheet-sync.sql) run once more (it adds `tasks.done_full`); until then ticking works but always logs Minimum.

Settings shows when Cadence last wrote, and any day it couldn't write with the reason (for example "No access to the Sheet: share it with …", or a goal that isn't in the Goals tab). Function logs are under **Edge Functions → sheet-sync → Logs**. In demo mode the section is disabled.

### Text reminders

Cadence texts you when a block starts, 10 minutes in if you haven't started it, when its session ends, after two misses in a row in a category, on mornings with nothing planned, and at 10 PM with a check-in. You answer in a few words and Cadence updates itself. Texts about a block name only its category, because they pass through a shared number.

The check-in says how today's blocks went, then names every open task due today or before, and asks what happened. With a Claude API key you can answer it normally: "i was busy today, i'll do it tmr" moves the due dates and keeps the reason as a note in that category. "finished the resume one" ticks a task off. It doesn't come on days with nothing planned and nothing due. Change its time, or turn it off, under Settings → Texts.

| Reply | Does |
| --- | --- |
| `GO` | Starts the block. It ends on time with Cadence closed |
| `4pm`, `4:30`, `tomorrow 9am`, `fri 2pm`, `+30` | Moves it. A bare time is the next one inside your day start and wind-down. A missed or skipped block stays on record, and a new one is added |
| `SKIP too tired` | Skips it with that reason. `SKIP` alone asks why |
| `DONE` | Finishes the running session |
| `20`, after a session ends | Lowers the minutes logged. `bass 20 min` names which session |
| `TODAY` | Lists today's blocks and the tasks due today. A block left its normal color in Google Calendar counts as done once it's over (no minutes are logged). One colored Flamingo, Tomato or any of Google's newer colors, like Radicchio, didn't happen, and it asks for a new time. If a task has no time set aside, it asks when you want to do it, or whether one of the blocks is for it. Answer with a time and it's added as a block (needs `ANTHROPIC_API_KEY`) |
| `SAME`, or `bass 8:30, leetcode 2` | Copies your last planned day, or plans one block each, as long as that category's last one. They're added to Google Calendar if your timeblocks come from there |
| `SHORTER`, `DROP` | Halves, or skips, that category's blocks for the rest of the week |
| `PAUSE`, `PAUSE 5 days`, `RESUME` | Stops texts for the rest of today or that many days, or turns them back on |

A reply is about the last text from the past 12 hours, unless it names a category: `skip bass`, `leetcode 4pm`, `go bass`. Every change gets an answer, and anything else gets a list of the replies.

**Writing normally (optional).** With a Claude API key, anything that isn't one of those replies goes to Claude: "what's tomorrow look like?", "how much bass this week?", "push thursday's bass to 3 and skip leetcode, sore hand". Claude picks from the same actions or answers in a sentence or two. The same rules decide what's allowed, a skip reason has to be in your own words, and Cadence reports what it changed. It can't log time Cadence didn't track, change past days, or add, rename or delete tasks. Claude gets your text, the last few texts, your category names and goals, two weeks of block times and statuses, minutes logged, and your open tasks with their names and due dates. An answer that names a task passes through Sendblue; so does the nightly check-in. Other reminders and the usual replies only name the category, except that an answer uses the title of a block without one. It isn't sent skip reasons saved in the app, or a block's title unless it has no category. The usual replies never go to Claude. Past 60 texts in 24 hours it isn't asked.

It runs with Cadence closed. A Postgres job checks every minute and queues texts in `text_messages`, `pg_net` pings the `cadence-text` Edge Function, and the function sends them through [Sendblue](https://sendblue.com). Replies come back to the same function, which acts on them with the functions in `supabase/session-actions.sql`. A second job ends timed blocks whose timer ran out with no window open. If you started by text, it also moves on to the next block and closes the session.

One-time setup:

1. **Sendblue.** Create an account and text its number once from your phone. It can't text you before that.
2. **Deploy the Edge Function** from the repo root, linked to your project as in step 4 of the Sheet setup above. Make two secrets with `openssl rand -hex 32`, one for Postgres and one for Sendblue, then:

   ```bash
   npx supabase secrets set CADENCE_TEXT_SECRET=<the first> SENDBLUE_WEBHOOK_SECRET=<the second> SENDBLUE_API_KEY_ID=<key id> SENDBLUE_API_SECRET_KEY=<secret key> SENDBLUE_FROM_NUMBER=<your Sendblue number, like +15551234567>
   ```

   ```bash
   npx supabase functions deploy cadence-text --no-verify-jwt
   ```

   Neither Postgres nor Sendblue is a signed-in user, so the function checks those secrets instead and does nothing without them. To read timeblocks from Google Calendar, and move events along with their blocks, it also needs `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`, the same two as the Claude connector.
   To let Claude read the texts that aren't one of the usual replies, set `ANTHROPIC_API_KEY` too ([Quick capture](#quick-capture) has how to get one). Each of those texts costs a cent or two.
3. **Point Sendblue at it**, with the second secret:

   ```bash
   curl -X POST https://api.sendblue.com/api/account/webhooks \
     -H "sb-api-key-id: <key id>" -H "sb-api-secret-key: <secret key>" -H "Content-Type: application/json" \
     -d '{"type":"receive","webhooks":[{"url":"https://<your-project-ref>.supabase.co/functions/v1/cadence-text/inbound","secret":"<the second>"}]}'
   ```
4. **SQL.** Run [`supabase/text-reminders.sql`](supabase/text-reminders.sql), then [`supabase/session-actions.sql`](supabase/session-actions.sql), in the SQL editor (after `schema.sql` and `week.sql`; safe to re-run). The first replaces the Discord reminder job if you had it. If `create extension` is refused, enable **pg_cron** and **pg_net** under Database → Extensions first.
5. **Tell Postgres where the function is.** In the SQL editor, with your project ref and the first secret:

   ```sql
   select vault.create_secret('https://<your-project-ref>.supabase.co/functions/v1/cadence-text', 'cadence_text_url');
   select vault.create_secret('<the first>', 'cadence_text_secret');
   ```
6. **In Cadence: Settings → Texts.** Save your phone number, then **Send test message**. Reply `TODAY` to check that replies work.

Updating from texts with links: add `SENDBLUE_WEBHOOK_SECRET`, deploy again, do step 3, and only then step 4, so no text asks for a reply before replies work.

Settings shows whether texts are working, with the last error if they aren't. A failed text is tried three times and a late one is dropped. No more than 20 reminders and 60 answers go out in a day. *Pause* stops reminders until the date you pick, and blocks missed while paused don't count toward a call-out. Function logs are under **Edge Functions → cadence-text → Logs**. If a reply gets no answer, look there first: a text from any number but the one in Settings is ignored, including one your iPhone sends from an email address (Settings → Apps → Messages → Send & Receive).

### Claude connector

Add Cadence to Claude as a custom connector, and Claude can read your categories, to-dos, planned sessions, minutes and notes, add to them, and move, start, skip or finish a session. It is a remote MCP server (the `cadence-mcp` Edge Function). Claude signs in through Supabase Auth's OAuth 2.1 server, which is in beta, and you approve it on Cadence's `/oauth/consent` page. Every tool runs as you, so row-level security limits Claude to your rows, as it does in the app. There are no tools to delete anything or change settings.

| Tool | What it does |
| --- | --- |
| `list_categories` | Categories with weekly goals and minutes this week, plus your timezone and today's date |
| `list_tasks` | To-dos: open (sorted by due date, then priority), done, or all; optionally one category. Each has its `level` (`full`, `minimum` or null) |
| `list_planned_sessions` | Week timeblocks between two dates, with status and skip reasons |
| `minutes_by_category` | Minutes worked per category between two dates |
| `recent_notes` | Latest pro/delta notes, optionally one category |
| `suggest_split` | Cadence's own split (`lib/split.ts`) of N minutes across tasks. It only suggests: nothing starts |
| `add_task`, `complete_task` | Add a to-do, or tick one off. Ticking one off also counts toward the Google Sheet, like doing it in the app. `level` says Full or Minimum for a Sheet-synced category (on `add_task`, the level it logs at when it's ticked off without one). `add_task` with `due_date` and `due_time` also puts it on your Google Calendar |
| `add_planned_session` | Plan a timeblock. It goes on the Google calendar your timeblocks come from, or else on your primary one if you connected it (`add_to_google_calendar: false` skips that). Times are read in your timezone; Claude is warned about overlaps. The result has the Google event's id and link |
| `move_planned_session` | Move a timeblock, with its reminders and the Google Calendar event Cadence made for it. A missed or skipped one stays on record, and a new block is added |
| `start_planned_session` | Start a block's timer. It runs by itself with Cadence closed and ends on time |
| `skip_planned_session` | Skip a block, with your reason |
| `finish_session` | End the running session, or lower the minutes of the last one from today |
| `add_note` | File a pro and/or delta under a category, saved with source `claude` |

1. **SQL.** Run [`supabase/connector.sql`](supabase/connector.sql) in the SQL editor (safe to re-run). It adds three small functions the tools call (your timezone, minutes per category for a date range, local time to instant), all running as the caller. To move, start, skip and finish sessions, also run [`supabase/text-reminders.sql`](supabase/text-reminders.sql) and then [`supabase/session-actions.sql`](supabase/session-actions.sql); the first also has the job that ends a session on time.
2. **Asymmetric signing keys.** The function verifies Claude's token against your project's public keys, so the project has to sign tokens with an asymmetric key, not the legacy JWT secret. In **Project Settings → JWT Keys**, click **Migrate JWT secret**, then **Rotate keys** to the new standby key. Signed-in users stay signed in, because the old secret stays trusted. Don't revoke the legacy secret while anything still uses the legacy `anon` or `service_role` keys. Also check that **Project Settings → API Keys** has a publishable key. Supabase passes it to Edge Functions as `SUPABASE_PUBLISHABLE_KEYS`.
3. **Turn on the OAuth server.** In **Authentication → OAuth Server**, enable it, set **Authorization Path** to `/oauth/consent`, and enable **dynamic client registration** so Claude can register itself. Supabase sends people to *Site URL* + that path, so *Site URL* (step 4 of Connect Supabase) must be where the app runs. With dynamic registration, any app can register, but it still needs you to sign in and click Allow.
4. **Deploy the function** from the repo root (it bundles `lib/split.ts` and `lib/format.ts` with it). Deploy it again after an update that adds tools:

   ```bash
   npx supabase functions deploy cadence-mcp --no-verify-jwt
   ```

   `--no-verify-jwt` lets Claude read the discovery document (`/functions/v1/cadence-mcp/oauth-protected-resource`) without a token. The function checks the token itself on every other request.

   **Google Calendar (optional).** To let `add_planned_session` and timed `add_task` calls add events, connect Google Calendar in Settings first (see "Connect Google Calendar"), re-run [`supabase/google.sql`](supabase/google.sql) (it adds `planned_sessions.google_event_id`, so the Week page doesn't show a block and its event twice), and give the function the same OAuth client the app uses, so it can refresh your Google token:

   ```bash
   npx supabase secrets set GOOGLE_CLIENT_ID=<same as Vercel> GOOGLE_CLIENT_SECRET=<same as Vercel>
   ```

   Without them the tools still work, and their result says why the event wasn't added. Moving a block through Claude moves its event. Moving or deleting it in Cadence doesn't change the event.
5. **In Claude**: **Settings → Connectors → Add custom connector**, and paste the address from Cadence's **Settings → Claude connector** (`https://<your-project-ref>.supabase.co/functions/v1/cadence-mcp`). Click **Connect**, sign in to Cadence if asked, and click **Allow**.

Try "What's on my plate this week?" or "Plan 45 minutes of LeetCode tomorrow at 7pm". **Settings → Claude connector** lists connected apps, with **Disconnect** for each. Function logs are under **Edge Functions → cadence-mcp → Logs**.

### Quick capture

The box at the top of the **Tasks** page turns a typed note or a voice memo into suggested to-dos and calendar events. Type "dinner with Julia 7pm Thursday at Pho 79, finish resume by Friday" and press Enter, or click the microphone and talk. Claude reads the note and decides, for each thing in it, whether it is a **task** (something to do, maybe with a due date) or an **event** (something at a time). Each suggestion is a card you can edit: task title, category, priority and due date; event title, time and location. **Nothing is saved until you click Add** on a card (or **Add all**). Tasks go to your to-do list; events go to your primary Google Calendar. Without Google Calendar connected, event cards offer **Make it a task** instead.

1. **Claude API key.** Create one at [platform.claude.com](https://platform.claude.com) (**API keys**), and put it in `.env.local` as `ANTHROPIC_API_KEY` and in your host's environment variables (server-only: no `NEXT_PUBLIC_`). Only signed-in users can call `/api/capture`, so nobody else can spend it. It uses Claude Opus 5.5 at low effort: roughly a cent or two per capture. Without the key, the box says quick capture isn't set up and the rest of the app works as before.
2. **Voice memos.** Run [`supabase/capture.sql`](supabase/capture.sql) in the SQL editor (safe to re-run). It creates the `memos` table and a private Storage bucket, `memos`, where each user can only reach their own folder. Recordings are kept for 7 days, with their transcript, under **Voice memos** on the Tasks page (play, suggest again, delete). Older ones are deleted, file and row, the next time you open the Tasks page.
3. **Events.** Connect Google Calendar (above). If you connected before quick capture, add the `calendar.events` scope and click **Reconnect** in Settings → Calendars, or adding an event says Cadence can only read your calendar.

Speech becomes text in the browser (the Web Speech API), so voice works in Chrome, Edge and Safari; Firefox records the memo but can't transcribe it, so type what you said. Chrome sends the audio to Google's speech service to transcribe it. Recordings stop after 5 minutes. In demo mode, quick capture works if the server has `ANTHROPIC_API_KEY`, recordings aren't kept, and events can only become tasks. Demo mode has no sign-in, so anyone who can open it can spend the key: don't set the key on a public demo deployment.

## Deploy (Vercel or Netlify, free tier)

Import the repo, set `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` (and `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` if you use Connect Google Calendar, and `ANTHROPIC_API_KEY` for quick capture) as environment variables, and deploy. Then update the Supabase Site URL and redirect URL (step 4) to the deployed origin, and add the deployed `/api/google/callback` to the Google OAuth client's redirect URIs.

**Free-tier caveat:** Supabase pauses free projects after about a week with no activity. While paused, the app can't load data (and the Claude connector, Sheet sync and text reminders don't run). Resume the project from the Supabase dashboard.

## How it works

| Where | What |
| --- | --- |
| `lib/split.ts` | The split algorithm (deadline urgency + priority + who got shorted last session). Pure, so the Claude connector's `suggest_split` uses it too. |
| `lib/store.tsx` | One client-side store: loads all data once, writes through to the backend, derives the live session, schedules the hard stop. |
| `lib/backend.ts` | Supabase backend, plus a localStorage backend for demo mode. |
| `components/SwitchOverlay.tsx` | The full-screen hard stop. Rendered from the root layout, so it appears on any page. |
| `app/(app)/week/page.tsx` | The Week page: calendar events in colour, translucent timeblocks you drag on, move and resize. Each timeblock is a `planned_sessions` row; **Plan & start** fills the Plan page from it. |
| `app/api/calendar/route.ts`, `lib/load-calendars.ts`, `lib/ical.ts` | Reads the user's calendars server-side and expands recurring events for the requested range. |
| `app/api/agenda/route.ts`, `lib/agenda.ts`, `lib/supabase/bearer.ts` | The Mac app's view of the next 24 hours: calendar events and Week blocks as one list. Signed in by token instead of cookies. |
| `mac/` | The Mac app (Swift). It shares the account and data, not code. |
| `app/api/google/*`, `lib/google.ts`, `lib/useGoogleCalendar.ts` | Connect Google Calendar: the OAuth round trip (`connect` → Google → `callback`), the stored grant in `google_connections`, and the import that keeps one feed per Google calendar in `day_settings.calendars`. |
| `supabase/sheet-sync.sql`, `supabase/functions/sheet-sync/`, `supabase/functions/_shared/sheet.ts` | Google Sheet sync: triggers queue (goal, day) rows in `sheet_sync`, `cadence_sheet_day()` sums a day up, and the Edge Function finds the row (its note key, else the Planned row, else the first empty row) and writes A–H. `pnpm test` runs the row logic's tests. |
| `supabase/text-reminders.sql`, `supabase/functions/cadence-text/`, `supabase/functions/_shared/messenger.ts` | Text reminders: `cadence_reminder_tick()` queues texts, `cadence_session_tick()` ends blocks with no window open, and the Edge Function sends the queue. `messenger.ts` is the only file that knows about Sendblue. |
| `lib/when.ts`, `supabase/functions/_shared/replies.ts` | Text replies: `when.ts` reads the words and times (pure, unit-tested), `replies.ts` acts on them and writes the answer. `cadence-text/inbound.ts` checks Sendblue's signature first. |
| `supabase/functions/_shared/understand.ts`, `supabase/functions/cadence-text/claude.ts` | Texts `when.ts` can't read: what Claude is told, the checks on what it says, and the call itself. |
| `supabase/functions/_shared/calendar-sync.ts`, `cadence_sync_calendar_as()` in `supabase/session-actions.sql` | Timeblocks from Google Calendar: reads the calendar picked in Settings and makes `planned_sessions` match it. The `cadence-text` function runs it every minute and before each answer. |
| `supabase/text-log.sql`, `supabase/functions/_shared/text-log.ts` | Copies texts to the Sheet's Texts tab. |
| `supabase/session-actions.sql`, `supabase/functions/_shared/plan.ts` | Move, start, skip and finish from outside the app: one Postgres function each, and the task picking that `suggest_split` and starting share. The app has its own code for these, in `lib/store.tsx`. |
| `supabase/functions/cadence-mcp/`, `supabase/connector.sql` | The Claude connector: `index.ts` checks the caller's token and serves the OAuth discovery document (`@supabase/server`), and `server.ts` defines the MCP tools, which run as that user through RLS. |
| `app/oauth/consent/page.tsx`, `components/ClaudeSettings.tsx` | The consent page Supabase's OAuth server sends you to (Allow and Deny are a Server Action that redirects back to Claude), and Settings → Claude connector (the address to paste, connected apps, Disconnect). |
| `components/Capture.tsx`, `app/api/capture/route.ts`, `lib/capture.ts` | Quick capture: the box, voice recording and suggestion cards; the route that asks Claude for structured suggestions and checks them; the shared types and date helpers. |
| `app/api/google/events/route.ts` | Adds one confirmed event to the primary Google Calendar (`insertEvent` in `lib/google.ts`). |
| `proxy.ts` | Next 16's middleware: refreshes the Supabase session and redirects signed-out visitors to `/login`. |
| `components/DesktopOverlay.tsx` | The desktop overlay at `/overlay`: current block, session, last note and tasks in one small panel. |
| `desktop/` | The Electron shell that pins `/overlay` to the top-right of your screen. |

- **Timer** is wall-clock based (`session_blocks.resumed_at` + `spent_seconds`), so it survives tab sleep and reloads. Reopening the app mid-session resumes the current block.
- **Quick notes** are saved on the block (`quick_notes`) and prefill the hard-stop form. Hard-stop drafts are kept in localStorage until submitted.
- **Block end** plays a chime and shows a system notification if you allowed notifications (you're asked when you begin a session). On your phone, use text reminders.
- **Require a note at hard stop** is a setting (Settings → Hard stop), on by default.

## Mac app

`mac/` is a native menu bar app that sits beside the MacBook notch: a walk timer, an open-mouth nudge, and your calendar ("22m left", "in 8m"). It reads `GET /api/agenda` with your Cadence sign-in. See `mac/CLAUDE.md` to build it and `mac/docs/progress.md` for how it works.

## Desktop overlay (macOS)

A small panel that floats over your other apps in the top-right corner of the screen. It shows the running block and timer, the session ribbon, your last note for the category, and your tasks. It stays faint until you hover it, clicks pass through it until then, and it turns solid with the hard-stop prompt when a block ends.

```bash
pnpm dev                  # the app must be running; the overlay loads it
cd desktop && npm install # first time only
npm start                 # or `pnpm desktop` from the repo root
```

To install it as an app instead, run `pnpm desktop:build` on your Mac (after `cd desktop && npm install`), then drag `desktop/dist/mac-arm64/Cadence.app` (or `dist/mac/` on an Intel Mac) into Applications. The packaged app loads production (`PRODUCTION_URL` in `desktop/main.js`), so no local server is needed. Add it under **System Settings → General → Login Items** to start it when you log in.

- **Signing:** the build signs ad hoc, which needs no Apple Developer account and runs on the Mac that built it. If macOS blocks a copy from another Mac, open it once, then choose **Open Anyway** in **System Settings → Privacy & Security**.
- **⌥⌘K** shows and hides the overlay. **Open Cadence** in its footer opens the full app in a window of its own. That window shares the overlay's sign-in and demo data, so use it rather than your browser in demo mode.
- **Settings** come from environment variables: `CADENCE_URL` (default `http://localhost:3000` with `npm start`, production in the packaged app), `CADENCE_OVERLAY_TONE` (`dark` or `light`), `CADENCE_OVERLAY_OPACITY` (0.5–0.95 when hovered, default 0.72) and `CADENCE_OVERLAY_REST` (0.1–0.6 at rest, default 0.3).
- **Sync:** a change shows up in every open window within a moment. Windows of the same app or browser tell each other after every save. Other devices come through Supabase Realtime, which needs the tables in the `supabase_realtime` publication: the last block of `supabase/schema.sql`. The overlay also re-checks every 15 seconds and on focus. Before a block's hard stop fires, the app re-checks that no other window paused or ended it.
- `/overlay` also works in an ordinary browser tab, without the always-on-top window.
