# Quick capture (handoff)

The box at the top of the Tasks page turns a typed note or a voice memo into suggested to-dos and Google Calendar events. Claude decides, for each thing in the note, whether it is a task or an event. Every suggestion is an editable card, and nothing is written until the user clicks **Add** on it (or **Add all**). Setup is in the README under "Quick capture".

## Pieces

| File | Role |
| --- | --- |
| `components/Capture.tsx` | The box (Enter suggests, Shift+Enter is a new line), the microphone, the suggestion cards, and the **Voice memos** list. Tasks are added through the store's `addTask`, like the quick-add row. Events go to `/api/google/events`. |
| `app/api/capture/route.ts` | `POST /api/capture`. Signed-in users only (in Supabase mode). Sends the note, the current local time and timezone, and the user's category names to Claude, with a zod schema as structured output, then checks every item (`clean()`). Saves nothing. |
| `lib/capture.ts` | Shared types (`Suggestion`, `CaptureRequest`, `CaptureResponse`), `MEMO_DAYS = 7`, `MAX_TEXT`, and date helpers (`isDay`, `isLocal`, `nextDay`, `whenLabel`). |
| `app/api/google/events/route.ts`, `insertEvent` in `lib/google.ts` | `POST /api/google/events`: adds one confirmed event to the primary calendar. Timed events are sent as wall-clock `dateTime` plus the browser's IANA `timeZone`. All-day events use `date`, with Google's exclusive end (the card's inclusive end plus one day). |
| `supabase/capture.sql` | The `memos` table (owner-only RLS) and the private `memos` Storage bucket, with policies limiting each user to `<their id>/…`. |

## Decisions

- **Two kinds only, task and event.** A task can carry a due date; an event has a time (or is all-day) and goes to Google Calendar. If Google isn't connected, an event card offers **Make it a task**, which keeps the title and uses the event's day as the due date.
- **Confirm before writing.** The route only suggests. Cards are editable (title, category, priority, due date; or time, all-day and location). A task needs a category before it can be added, because every Cadence task has one; Claude preselects one when the note clearly fits a category.
- **The server checks Claude's answer.** Category names are matched to ids (case-insensitive), invalid dates are dropped, an event without a valid start becomes a task, a missing or backwards end becomes start + 1 hour, and blank titles are dropped. The note is wrapped in `<note>` tags and the system prompt says to treat it as content, not instructions.
- **Model.** `claude-opus-5-5` at `effort: "low"` with structured outputs (`client.beta.messages.parse` + `betaZodOutputFormat`). Server-side refusal fallbacks are on (`server-side-fallback-2026-07-01`, `fallbacks: "default"`). Claude Haiku 5.5 would cost far less per capture, if quality holds; change `MODEL` in the route.
- **Voice.** The browser records with `MediaRecorder` and transcribes with the Web Speech API at the same time (continuous, restarted after pauses, 5-minute cap). The transcript fills the box and is sent as a voice note, so Claude knows to skip filler. Firefox has no speech recognition: the recording is kept and the user types what they said.
- **Recordings are kept 7 days.** In Supabase mode the audio goes to Storage at `memos/<user id>/<memo id>.<ext>` and a `memos` row keeps the transcript. Opening the Tasks page deletes memos older than `MEMO_DAYS`, file first, then row. Playback uses a one-hour signed URL. Demo mode keeps no recordings.
- **Google scopes.** `calendar.events.readonly` became `calendar.events` (read and write events). Connections made earlier keep reading; adding an event with them fails with a "Reconnect" message, and Settings → Calendars now has a **Reconnect** link.

## What was verified

- `npx tsc --noEmit`, `npm run lint`, `npm run build`, `npm test`.
- **The route** against a local stand-in for the Messages API: the request had the model, `max_tokens`, effort, `fallbacks`, the beta headers and the JSON schema; the user message had the date, timezone, categories and the note. The canned answer was cleaned as designed (category matched, bad dates dropped, a startless event became a task, a backwards end fixed, a blank title dropped). An empty answer, an empty note and a bad clock were handled.
- **The Tasks page in demo mode** (Playwright, Chromium, with a fake `SpeechRecognition` and Chromium's fake microphone): 19 checks. Six cards appear and nothing is saved before Add; event cards offer **Make it a task** without Google; a task without a category shows "Pick a category first." and adds after one is picked; **Make it a task** carries the day over as the due date; dismiss works; added tasks appear in the list; recording shows the transcript live and then suggests from it; no console errors. Desktop and phone widths were checked by screenshot.
- **`insertEvent`** with a mocked `fetch`: timed and all-day request bodies, the exclusive all-day end, and the read-only grant's 403 becoming the "Reconnect" error.
- **`capture.sql`** on local Postgres 16 with Storage stubs: loads twice; a user can't add a memo row or a file for someone else, can't see or delete another user's memos or files, and can delete their own.

Not verified here: a real Claude API call, a real Google Calendar insert, and real Supabase Storage uploads. See the manual test below.

## Manual test (after deploying)

1. Set `ANTHROPIC_API_KEY`, run `supabase/capture.sql`, and in Settings → Calendars click **Reconnect** (allow both permissions).
2. On Tasks, type `dinner with Julia 7pm Thursday at Pho 79, finish resume by Friday` and press Enter. Expect an event card (Thursday 7:00–8:30 PM, Pho 79) and a task card (due Friday).
3. Click **Add to calendar**: the card is replaced by "Added to Google Calendar: Dinner with Julia" with an **Open** link to the event in Google Calendar. Delete that test event in Google Calendar afterwards.
4. Pick a category on the task card, click **Add task**, and check the to-do list.
5. In Chrome, click the microphone, say "remind me to email the recruiter tomorrow and I have a dentist appointment Monday at ten", and click stop. Expect the transcript in the box, two cards, and a memo under **Voice memos** that plays back. Delete the memo.
