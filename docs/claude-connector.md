# Claude connector (handoff)

Claude reaches Cadence through a remote MCP server, the `cadence-mcp` Edge Function. Claude signs in through Supabase Auth's OAuth 2.1 server (beta), and the user approves it on `/oauth/consent`. Setup steps are in the README under "Claude connector". The Google Sheet half of this work is in `docs/sheet-sync.md`.

## Pieces

| File | Role |
| --- | --- |
| `supabase/functions/cadence-mcp/index.ts` | `Deno.serve` + `@supabase/server`. `withOAuthProtectedResource()` answers `GET …/cadence-mcp/oauth-protected-resource` (RFC 9728) and adds `WWW-Authenticate: Bearer resource_metadata=…` to 401s. `withSupabase({ auth: "user" })` verifies the bearer token against the project's JWKS and hands over a client that carries it. |
| `supabase/functions/cadence-mcp/server.ts` | The fourteen tools (`@modelcontextprotocol/server`, zod schemas), registered on a fresh `McpServer` per request because Edge Functions are stateless. |
| `supabase/session-actions.sql` | Move, start, skip and finish, one function each (connector 1.2, below). |
| `supabase/connector.sql` | `cadence_user_tz()`, `cadence_minutes(from_day, to_day)` and `cadence_local_ts(local)`. All `security invoker`, granted to `authenticated` only. |
| `app/oauth/consent/page.tsx` | Server Component. Reads the request with `getAuthorizationDetails`, then Allow and Deny are one Server Action calling `approveAuthorization` / `denyAuthorization` and redirecting to the returned `redirect_url`. |
| `components/ClaudeSettings.tsx` | Settings → Claude connector: the address to paste, connected apps (`listGrants`), Disconnect (`revokeGrant`). |

## Decisions

- **The tools run as the user, never with a secret key.** RLS is the only access control, as in the web app, and a bug in a tool can't reach another user's rows. The function holds no secret of its own; `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` only refresh the user's own Google grant.
- **No delete tools,** and none that change settings. Starting and ending sessions was left out at first; connector 1.2 added it. Done tasks are reversible in the app. Notes are filed with `source = 'claude'`, which `notes` already allowed.
- **Times.** `add_planned_session` takes ISO 8601 with an offset, or a wall-clock `YYYY-MM-DDTHH:MM` that Postgres reads in the user's `day_settings.timezone`, the zone the Week page writes. `list_categories` returns that zone and today's date, so Claude can resolve "tomorrow at 7pm". Date ranges are local dates, matching the Sheet and the Week page.
- **`suggest_split` reuses `lib/split.ts` unchanged,** with the same context the Plan page builds: the last finished session's minutes per category, and days since each category was touched. With no task ids it picks tasks the way a Week block's **Plan & start** does: the top 1–4 open tasks by due date and priority, one per 35 minutes. To let Deno import `lib/split.ts`, `lib/format.ts` and `lib/types.ts`, their relative imports now carry `.ts` (with `allowImportingTsExtensions` in `tsconfig.json`). The Supabase CLI bundles files from anywhere in the repo.
- **The consent decision is a Server Action, not a route handler.** Next checks the `Origin` header of Server Action posts, which covers cross-site form posts. Without JavaScript the form still works (a 303 to Claude). The page skips the app chrome (`AppChrome`'s auth paths) because it is a sign-in step.
- **Asymmetric signing keys are required.** `@supabase/server` verifies tokens against the JWKS and refuses HS256. The README walks through **Migrate JWT secret** → **Rotate keys**.
- `sheet-sync` now prefers the new secret key (`SUPABASE_SECRET_KEYS.default`) over the legacy `SUPABASE_SERVICE_ROLE_KEY`, so turning off legacy keys after the rotation doesn't break the Sheet.

## Levels and Google Calendar (connector 1.1)

- **`level` mirrors the app's Full/Minimum choice** (`cadence-mcp/level.ts`, the same rules as `setTaskDone` in `lib/store.tsx`). It is kept in `tasks.done_full` only for a category with a `sheet_goal`; elsewhere the tool says it isn't kept. `complete_task` still takes `full` (deprecated); giving both and disagreeing is an error. On an already-done task, `level` corrects how it was logged, which re-queues the Sheet day through the existing trigger. `add_task`'s `level` is stored on the open task and stands when it's completed without one. With no level, nothing is written to `done_full`, exactly as before.
- **Projects that haven't re-run `sheet-sync.sql`** (no `done_full`): `list_tasks` falls back to the old columns with `level: null`, and the writes save without a level, with a note saying to re-run it.
- **Ticking a task off doesn't write to Google Calendar,** in the app or here. It updates the Sheet (`cadence_sheet_on_task` queues the day).
- **Calendar events.** `_shared/gcal.ts` reads the caller's `google_connections` row (RLS), refreshes the access token with `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` when it's within a minute of expiry, caches it in the row like `lib/google.ts`, and posts to `calendars/primary/events`. The grant from Settings already has `calendar.events` (added for quick capture), so no new scope was needed. A grant from before quick capture is read-only and gets a "reconnect" message. The event's private extended property `cadence` is `planned_session:<id>` or `task:<id>`.
- **A calendar failure never fails the tool.** The Cadence row is saved, and `google_calendar` says `{ event_id, link }` or `{ error, code }` (`not-connected`, `not-configured`, `read-only`, `revoked`, `api-off`, `error`).
- **No time on tasks.** Tasks only have a `due_date`, so `add_task`'s `due_time` and `duration_minutes` only shape the Google event; Cadence doesn't store the time.
- **The Week page hides a Google event whose id is a block's `google_event_id`,** so a block made through Claude shows once. If the block is deleted, the event shows again (it's still in Google Calendar).
- Verified on local Postgres with RLS through the real MCP handler, with Google faked: 31 checks for levels and events, the original 32 checks unchanged, and 5 on a project with the old `sheet-sync.sql` and no `google_event_id`. Unit tests: `cadence-mcp/level.test.ts`, `_shared/gcal.test.ts`.

## Session actions (connector 1.2)

- **Four tools, four functions.** `move_planned_session`, `start_planned_session`, `skip_planned_session` and `finish_session` each call one function in `supabase/session-actions.sql`, which checks the rules and writes in one transaction. Refusals are written for the user, and the tools pass them on as they are.
- **Who can call them.** The tools call `cadence_move_session()` and so on, which act on `auth.uid()`. Those wrap `…_as(uid, …)`, granted only to `service_role`, which text replies use (`_shared/replies.ts`). They bypass RLS, so every query in them filters by that user id.
- **A miss stays on record.** Moving a missed or skipped block plans a new one and leaves the old one's status alone. The Google event moves to the new block. Asking twice for the same time finds the block made the first time.
- **Starting** picks tasks with `_shared/plan.ts`, which `suggest_split` also uses. Unlike the app, it drops tasks that don't fit, so the timers never run past the planned end. A category with no open tasks gets one timed block without a task.
- **Sessions started here have `source = 'claude'`,** so `cadence_session_tick()` in `text-reminders.sql` moves them from block to block and closes them. One whose last timer has run out doesn't stop the next from starting in the 90 seconds before the job closes it.
- **`finish_session`'s `minutes` is the whole session's total,** and only the last timed block is lowered to reach it. A cut bigger than that block is refused.
- **Races.** Start and finish take a per-user advisory lock, then lock the session before its blocks, the same order the hard-stop job uses.

## What was verified (no Supabase project was reachable from the build machine)

- **SQL** on local Postgres 16 with stubs for `auth.uid()`, roles, Vault, pg_net and pg_cron. `connector.sql` loads twice cleanly. Without `day_settings` the timezone is UTC. `cadence_local_ts('2026-12-21 19:00')` gives 03:00Z, and in July 02:00Z (PDT). A block at 11:30 PM local counts on that local date, and running blocks don't count. Another user sees nothing. `anon` can't call the functions.
- **Tools, end to end:** the real `server.ts`, driven through `createMcpHandler` with JSON-RPC (`initialize`, `tools/list`, `tools/call`), against that Postgres as `authenticated` with RLS on. A small adapter turned the supabase-js query-builder calls into SQL. 32 checks passed:
  - the ten tools listed with schemas, and the read tools marked read-only;
  - the week runs Monday to Sunday; archived categories are hidden;
  - open tasks are sorted by due date; categories match by name in any case;
  - a planned session at 7 PM local is filed under its local date, not its UTC date;
  - `suggest_split` minutes add up;
  - `add_task` trims the title and fills in `user_id`; `complete_task` is idempotent;
  - wall-clock times are converted; overlaps are warned about; sessions under 15 minutes and unparseable times are refused;
  - `add_note` is filed as source `claude`;
  - another user's category, task and note can't be read or changed.
- **Auth discovery** by running `index.ts` under Deno. A request without a token gets 401 + `WWW-Authenticate: Bearer resource_metadata="https://<host>/functions/v1/cadence-mcp/oauth-protected-resource"`. The metadata names `https://<host>/auth/v1` as the authorization server. A garbage token gets 401 `INVALID_JWT`.
- **Consent page and Settings** in Chromium, on a Supabase-mode production build pointed at a local stand-in for Supabase Auth's endpoints:
  - signed out → `/login?next=/oauth/consent?authorization_id=…`;
  - the page shows the client, email, abilities and return host;
  - Allow → `…?code=…`; Deny → `…?error=access_denied`; already approved → a straight redirect;
  - an expired request shows the message; a malformed id never reaches Supabase;
  - a cross-origin post to the Server Action is refused and never reaches Supabase; a same-origin post without JS gets a 303 to the client;
  - Settings shows the address and the grant, and Disconnect sends `client_id`.
- **Demo mode:** `/`, `/tasks`, `/week`, `/settings` and `/oauth/consent` load with no console errors. The consent page and the Settings section say the connector needs Supabase.
- `npm run lint`, `npm run build`, `npm test`, and `deno check` of both functions.

**Not verified:** a real Supabase project (OAuth server, dynamic client registration, the deployed function, real JWKS verification), and Claude itself connecting.

## Manual test plan (after deploying)

1. Follow the README's "Claude connector" steps 1–4.
2. `curl -i https://<ref>.supabase.co/functions/v1/cadence-mcp/oauth-protected-resource` returns 200 JSON with `authorization_servers: ["https://<ref>.supabase.co/auth/v1"]`.
3. `curl -i -X POST https://<ref>.supabase.co/functions/v1/cadence-mcp` returns 401 with a `WWW-Authenticate` header naming that metadata URL.
4. `curl https://<ref>.supabase.co/.well-known/oauth-authorization-server/auth/v1` lists `registration_endpoint`. If it doesn't, dynamic registration is off.
5. In Claude, add the custom connector and click Connect. You should land on Cadence's consent page, or on sign-in first. Click Allow, and Claude should show the connector as connected, with fourteen tools.
6. Ask Claude "list my categories". The timezone and today's date should match Settings and the Week page.
7. Ask it to add a task to a category, then to mark it done. The task appears and then disappears from open tasks in Cadence within seconds (Realtime). If that category is mapped to a Sheet goal, the Sheet gets the day's row.
8. Ask it to plan 45 minutes of a category tomorrow at 7pm. The block appears on the Week page at 7:00 PM local.
9. Ask for a split of 90 minutes. The minutes add up to 90, with reasons.
10. Ask it to file a delta under a category. Start a session with a task in that category, and the note appears in the picker.
11. Ask it to move that session an hour later, then to start it, then to finish it. The Week page follows each time, and starting works with Cadence closed.
12. In Cadence, **Settings → Claude connector → Disconnect**. Claude's next call fails, and reconnecting shows the consent page again.
13. Sign in as a second account (or ask about a category id from another account). Nothing from the first account is visible.

## Known limits

- The OAuth 2.1 server is in beta. If Supabase changes the consent API, the page is the place to adjust (`supabase.auth.oauth.*`).
- `list_tasks` loads up to 1,000 open tasks in order to sort by due date and priority in the same way as the app.
- `suggest_split` reads every ended block to find when each category was last touched. That is fine at personal scale. If it gets slow, a view could do it.
- A paused free-tier project doesn't answer, so Claude reports the connector as unavailable until the project is resumed.
