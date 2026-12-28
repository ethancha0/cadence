// Cadence's MCP tools. index.ts serves them; every call runs as the signed-in user, so RLS applies.
import { McpServer } from "npm:@modelcontextprotocol/server@^2.6.0";
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { z } from "npm:zod@^4.3.6";
import { byDueThenPriority } from "../../../lib/format.ts";
import { computeSplit } from "../../../lib/split.ts";
import type { Category, Note, PlanItem, PlannedSession, Task } from "../../../lib/types.ts";
import { type Creds, createEvent, GCalError, type NewEvent, updateEvent } from "../_shared/gcal.ts";
import { loadPlanning, startBlocks, topTasks } from "../_shared/plan.ts";
import { LEVELS, levelOf, missingColumn, onAdd, onComplete, requested } from "./level.ts";

export type Db = SupabaseClient;

export interface Options {
  /** The OAuth client that Settings → Connect Google Calendar uses; defaults to the GOOGLE_CLIENT_ID / _SECRET secrets. */
  google?: Creds;
  /** For tests: stands in for Google's HTTP endpoints. */
  fetch?: typeof fetch;
}

const env = (k: string) => (globalThis as { Deno?: { env: { get(k: string): string | undefined } } }).Deno?.env.get(k) ?? "";
const TASK_COLS = "id, category_id, title, priority, due_date, done_at, created_at";
const levelParam = z.enum(LEVELS);
type Out = { content: { type: "text"; text: string }[]; isError?: boolean };

const ok = (value: unknown): Out => ({ content: [{ type: "text", text: JSON.stringify(value, null, 2) }] });
const fail = (message: string): Out => ({ content: [{ type: "text", text: message }], isError: true });
const must = <T>(r: { data: T | null; error: { message: string } | null }): T => {
  if (r.error) throw new Error(r.error.message);
  return r.data as T;
};

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const day = z.string().regex(DAY, "YYYY-MM-DD");

/** The user's local date for an instant, "YYYY-MM-DD". */
function localDay(tz: string, at = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit" }).format(at);
}
function addDays(d: string, n: number): string {
  const t = new Date(`${d}T00:00:00Z`);
  t.setUTCDate(t.getUTCDate() + n);
  return t.toISOString().slice(0, 10);
}
/** "Mon Dec 21, 7:00 PM" in the user's timezone. */
function localTime(tz: string, iso: string): string {
  return new Intl.DateTimeFormat("en-US", { timeZone: tz, weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }).format(new Date(iso));
}

async function timezone(db: Db): Promise<string> {
  return must(await db.rpc("cadence_user_tz")) as string;
}

/** A category by id or by name (case-insensitive), from the caller's own. */
async function findCategory(db: Db, ref: string): Promise<Category> {
  const cats = must(await db.from("categories").select("*")) as Category[];
  const hit = cats.find((c) => c.id === ref) ?? cats.find((c) => c.name.toLowerCase() === ref.trim().toLowerCase());
  if (!hit) throw new Error(`No category "${ref}". Categories: ${cats.filter((c) => !c.archived).map((c) => c.name).join(", ") || "none"}.`);
  return hit;
}

/** An instant from ISO 8601 with an offset, or a wall-clock "YYYY-MM-DDTHH:MM" read in the user's timezone. */
async function instant(db: Db, raw: string): Promise<string> {
  if (/(Z|[+-]\d{2}:?\d{2})$/i.test(raw)) {
    const t = Date.parse(raw);
    if (Number.isNaN(t)) throw new Error(`Not a time: ${raw}`);
    return new Date(t).toISOString();
  }
  if (!/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2})?$/.test(raw)) throw new Error(`Not a time: ${raw}. Use 2026-12-21T19:00 (your timezone) or an ISO time with an offset.`);
  return new Date(must(await db.rpc("cadence_local_ts", { local: raw.replace(" ", "T") })) as string).toISOString();
}

/** What supabase/session-actions.sql returns about a block. */
interface ActionBlock {
  id: string;
  category: string | null;
  label: string;
  starts_at: string;
  ends_at: string;
  google_event_id: string | null;
}

/** Calls one of the functions in supabase/session-actions.sql. Their refusals are written for the user, so they pass through. */
async function action<T>(db: Db, fn: string, args: Record<string, unknown>): Promise<T> {
  const r = await db.rpc(fn, args);
  if (r.error?.code === "PGRST202" || r.error?.code === "42883") throw new Error("Run supabase/session-actions.sql in the Supabase SQL editor first (see the README).");
  return must(r) as T;
}
const nameOf = (b: Pick<ActionBlock, "label" | "category">) => b.label || b.category || "Session";

/** Tools, registered on a fresh server per request (Edge Functions are stateless). */
export function cadenceServer(db: Db, opts: Options = {}): McpServer {
  const server = new McpServer({ name: "cadence", version: "1.2.0" });
  const run = (fn: () => Promise<unknown>) => fn().then(ok, (e) => fail(e instanceof Error ? e.message : String(e)));
  const creds = opts.google ?? { clientId: env("GOOGLE_CLIENT_ID"), clientSecret: env("GOOGLE_CLIENT_SECRET") };

  /** Writes to Google Calendar. A failure is reported in the result, never fails the tool: the Cadence write stands. */
  const onCalendar = async (write: () => Promise<{ id: string; link: string | null }>) => {
    try {
      const { id, link } = await write();
      return { event_id: id, link };
    } catch (err) {
      if (!(err instanceof GCalError)) console.error("Google Calendar write failed", err);
      return {
        error: err instanceof GCalError ? err.message : err instanceof Error && err.name === "TimeoutError" ? "Google timed out." : "Couldn't reach Google.",
        code: err instanceof GCalError ? err.code : "error",
      };
    }
  };
  const toCalendar = (e: NewEvent, calendarId?: string) => onCalendar(() => createEvent(db, creds, e, opts.fetch, undefined, calendarId));
  /** The Google calendar blocks come from, if the user picked one. That calendar has the last word on a block's time. */
  const blockCalendar = async (): Promise<string | undefined> => {
    const { data, error } = await db.from("day_settings").select("block_calendar").maybeSingle();
    if (error && !missingColumn(error, "block_calendar")) throw new Error(error.message);
    return (data as { block_calendar?: string | null } | null)?.block_calendar ?? undefined;
  };

  // ---------- read ----------

  server.registerTool(
    "list_categories",
    {
      title: "List categories",
      description:
        "The user's categories (their commitments, e.g. LeetCode, Bass) with each one's weekly goal and minutes logged this week (Monday to Sunday, the user's timezone). Also returns the user's timezone and today's date: use them to read and write times.",
      inputSchema: z.object({ include_archived: z.boolean().default(false) }),
      annotations: { readOnlyHint: true },
    },
    ({ include_archived }) =>
      run(async () => {
        const tz = await timezone(db);
        const today = localDay(tz);
        const monday = addDays(today, -((new Date(`${today}T12:00:00Z`).getUTCDay() + 6) % 7));
        const week = must(await db.rpc("cadence_minutes", { from_day: monday, to_day: addDays(monday, 6) })) as { category_id: string; minutes: number }[];
        const cats = must(await db.from("categories").select("*").order("position")) as Category[];
        return {
          timezone: tz,
          today,
          week: { from: monday, to: addDays(monday, 6) },
          categories: cats
            .filter((c) => include_archived || !c.archived)
            .map((c) => ({
              id: c.id,
              name: c.name,
              archived: c.archived,
              weekly_goal_minutes: c.weekly_goal_minutes ?? null,
              minutes_this_week: week.find((w) => w.category_id === c.id)?.minutes ?? 0,
            })),
        };
      }),
  );

  server.registerTool(
    "list_tasks",
    {
      title: "List tasks",
      description:
        "The user's to-dos: open ones by default, sorted by due date then priority. Filter by category (id or name) or status. Each task's level says how it logs to the Google Sheet: for a done task, \"full\" or \"minimum\" as it was checked off; for an open one, the level it was added with; null when none was given (logged as Minimum unless the day's minutes reach Full).",
      inputSchema: z.object({
        status: z.enum(["open", "done", "all"]).default("open"),
        category: z.string().optional().describe("Category id or name"),
        limit: z.number().int().min(1).max(200).default(50),
      }),
      annotations: { readOnlyHint: true },
    },
    ({ status, category, limit }) =>
      run(async () => {
        const catId = category ? (await findCategory(db, category)).id : null;
        const query = (cols: string) => {
          let q = db.from("tasks").select(cols);
          if (catId) q = q.eq("category_id", catId);
          if (status === "open") q = q.is("done_at", null);
          if (status === "done") q = q.not("done_at", "is", null).order("done_at", { ascending: false });
          return q.limit(status === "open" ? 1000 : limit);
        };
        let r = await query(`${TASK_COLS}, done_full`);
        if (missingColumn(r.error)) r = await query(TASK_COLS); // sheet-sync.sql not run (again) yet: no levels
        const tasks = must(r) as unknown as Task[];
        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        return (status === "open" ? [...tasks].sort(byDueThenPriority) : tasks)
          .slice(0, limit)
          .map(({ done_full, ...t }) => ({ ...t, category: cats.get(t.category_id) ?? null, level: levelOf(done_full) }));
      }),
  );

  server.registerTool(
    "list_planned_sessions",
    {
      title: "List planned sessions",
      description:
        "Timeblocks planned on the Week page between two local dates (inclusive), with status (planned, started, caught_up, skipped, missed) and the reason given for a skip.",
      inputSchema: z.object({ from: day, to: day }),
      annotations: { readOnlyHint: true },
    },
    ({ from, to }) =>
      run(async () => {
        const tz = await timezone(db);
        // Widen by a day each side in UTC, then keep the rows whose local date is in range.
        const rows = must(
          await db
            .from("planned_sessions")
            .select("id, category_id, starts_at, ends_at, label, plan, status, session_id, skip_reason")
            .gte("starts_at", `${addDays(from, -1)}T00:00:00Z`)
            .lt("starts_at", `${addDays(to, 2)}T00:00:00Z`)
            .order("starts_at"),
        ) as PlannedSession[];
        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        return rows
          .filter((p) => {
            const d = localDay(tz, new Date(p.starts_at));
            return d >= from && d <= to;
          })
          .map((p) => ({
            id: p.id,
            category: cats.get(p.category_id ?? p.plan[0]?.category_id ?? "") ?? null,
            starts: localTime(tz, p.starts_at),
            ends: localTime(tz, p.ends_at),
            starts_at: p.starts_at,
            ends_at: p.ends_at,
            label: p.label || null,
            status: p.status,
            skip_reason: p.skip_reason,
            tasks: p.plan.map((i: PlanItem) => ({ task_id: i.task_id, title: i.task_title, minutes: i.minutes || null })),
          }));
      }),
  );

  server.registerTool(
    "minutes_by_category",
    {
      title: "Minutes by category",
      description: "Minutes worked per category between two local dates (inclusive), from ended session blocks, with each category's weekly goal.",
      inputSchema: z.object({ from: day, to: day }),
      annotations: { readOnlyHint: true },
    },
    ({ from, to }) =>
      run(async () => {
        const rows = must(await db.rpc("cadence_minutes", { from_day: from, to_day: to })) as { minutes: number }[];
        return { from, to, total_minutes: rows.reduce((a, r) => a + r.minutes, 0), categories: rows };
      }),
  );

  server.registerTool(
    "recent_notes",
    {
      title: "Recent pro/delta notes",
      description: "The user's latest pro (what worked) and delta (what to change) notes, newest first, optionally for one category. Pinned notes are flagged.",
      inputSchema: z.object({ category: z.string().optional().describe("Category id or name"), limit: z.number().int().min(1).max(100).default(10) }),
      annotations: { readOnlyHint: true },
    },
    ({ category, limit }) =>
      run(async () => {
        let q = db.from("notes").select("id, category_id, task_title, pro, delta, pinned, source, created_at").order("created_at", { ascending: false }).limit(limit);
        if (category) q = q.eq("category_id", (await findCategory(db, category)).id);
        const notes = must(await q) as Note[];
        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        return notes.map((n) => ({ ...n, category: cats.get(n.category_id) ?? null }));
      }),
  );

  server.registerTool(
    "suggest_split",
    {
      title: "Suggest a split",
      description:
        "Cadence's own split of a session across tasks: deadline urgency, priority, and categories shorted last session get more minutes. Give task ids, or a category (its top open tasks), or neither (the most pressing open tasks). Read-only: it doesn't start anything.",
      inputSchema: z.object({
        minutes: z.number().int().min(10).max(480),
        task_ids: z.array(z.string()).max(8).optional(),
        category: z.string().optional().describe("Category id or name"),
      }),
      annotations: { readOnlyHint: true },
    },
    ({ minutes, task_ids, category }) =>
      run(async () => {
        const { open, ctx } = await loadPlanning(db);
        let chosen: Task[];
        if (task_ids?.length) {
          chosen = task_ids.map((id) => {
            const t = open.find((x) => x.id === id);
            if (!t) throw new Error(`No open task ${id}.`);
            return t;
          });
        } else {
          const cat = category ? (await findCategory(db, category)).id : null;
          // Same pick as a Week block's Plan & start: 1–4 tasks by length.
          chosen = topTasks(open, minutes, cat);
        }
        if (!chosen.length) throw new Error("No open tasks to split.");

        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        const split = computeSplit(chosen, minutes, ctx);
        return split.map((s, i) => ({ block: i + 1, task_id: s.task.id, task: s.task.title, category: cats.get(s.task.category_id) ?? null, minutes: s.minutes, why: s.reason }));
      }),
  );

  // ---------- write ----------

  server.registerTool(
    "add_task",
    {
      title: "Add a task",
      description:
        "Add a to-do to a category. level (Sheet-synced categories only) is how it logs to the Google Sheet when it's completed without one: \"full\" for a task that is the whole goal for the day, \"minimum\" for part of it; leave it out to decide when it's completed. With due_date and due_time it also goes on the user's primary Google Calendar (if they connected it in Settings) for duration_minutes; the result's google_calendar has the event id and link, or why it couldn't be added. Cadence stores only the due date, not the time.",
      inputSchema: z.object({
        title: z.string().trim().min(1).max(300),
        category: z.string().describe("Category id or name"),
        priority: z.enum(["high", "medium", "low"]).default("medium"),
        due_date: day.optional().describe("YYYY-MM-DD"),
        level: levelParam.optional().describe("For Sheet-synced categories: the level it logs at when completed without one"),
        due_time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, "HH:MM, 24-hour").optional().describe("HH:MM in the user's timezone; needs due_date. Puts the task on Google Calendar"),
        duration_minutes: z.number().int().min(5).max(480).default(30).describe("Length of the Google Calendar event"),
        add_to_google_calendar: z.boolean().default(true).describe("false: don't put a timed task on Google Calendar"),
      }),
    },
    ({ title, category, priority, due_date, level, due_time, duration_minutes, add_to_google_calendar }) =>
      run(async () => {
        if (due_time && !due_date) throw new Error("due_time needs a due_date.");
        const cat = await findCategory(db, category);
        const w = onAdd({ synced: Boolean(cat.sheet_goal), level });
        const row: Record<string, unknown> = { title, category_id: cat.id, priority, due_date: due_date ?? null };
        let note = w.note;
        let r = await db.from("tasks").insert(w.value === undefined ? row : { ...row, done_full: w.value }).select().single();
        if (w.value !== undefined && missingColumn(r.error)) {
          r = await db.from("tasks").insert(row).select().single();
          note = "Saved without a level: run supabase/sheet-sync.sql again in the Supabase SQL editor to keep levels.";
        }
        const { done_full, ...task } = must(r) as Task;
        const out: Record<string, unknown> = { ...task, category: cat.name, level: levelOf(done_full), ...(note && { note }) };
        if (due_date && due_time && add_to_google_calendar) {
          const [tz, start] = [await timezone(db), await instant(db, `${due_date}T${due_time}`)];
          out.google_calendar = await toCalendar({
            title,
            description: `Cadence to-do · ${cat.name}`,
            start,
            end: new Date(Date.parse(start) + duration_minutes * 6e4).toISOString(),
            timeZone: tz,
            source: `task:${task.id}`,
          });
        }
        return out;
      }),
  );

  server.registerTool(
    "complete_task",
    {
      title: "Complete a task",
      description:
        "Mark a to-do done (it then counts toward the day), saved exactly as ticking it off in Cadence. If its category syncs to the Google Sheet, give level: \"full\" if the user finished it (logged as a Full session), \"minimum\" if they did part of it. Ask the user if you can't tell. Left out, the level the task was added with stands, else it logs as Minimum unless the day's minutes reach Full. On an already-done task, level corrects how it was logged. Doesn't touch Google Calendar, like the app.",
      inputSchema: z.object({
        task_id: z.string(),
        level: levelParam.optional().describe("For Sheet-synced categories: full = finished, minimum = did part"),
        full: z.boolean().optional().describe("Deprecated, use level. true = full, false = minimum"),
      }),
      annotations: { idempotentHint: true },
    },
    ({ task_id, level, full }) =>
      run(async () => {
        const want = requested(level, full);
        const pick = (cols: string) => db.from("tasks").select(cols).eq("id", task_id);
        let r = await pick("id, category_id, done_at, done_full");
        const hasLevels = !missingColumn(r.error);
        if (!hasLevels) r = await pick("id, category_id, done_at"); // sheet-sync.sql not run (again) yet
        const rows = must(r) as unknown as Task[];
        if (!rows.length) throw new Error(`No task ${task_id}.`);
        const t = rows[0];
        const cats = must(await db.from("categories").select("*").eq("id", t.category_id)) as Category[];
        const w = onComplete({ synced: Boolean(cats[0]?.sheet_goal), level: want, stored: t.done_full });
        let note = w.note;
        if (w.value !== undefined && !hasLevels) {
          w.value = undefined;
          note = "Saved without a level: run supabase/sheet-sync.sql again in the Supabase SQL editor to keep levels.";
        }
        const now = new Date().toISOString();
        if (t.done_at) {
          // Already done: only a level change is written (the Sheet re-logs the day).
          if (!want || w.value === undefined) return { id: t.id, done_at: t.done_at, level: levelOf(t.done_full), note: note ?? "already done" };
          const row = must(await db.from("tasks").update({ done_full: w.value, updated_at: now }).eq("id", task_id).select().single()) as Task;
          return { id: row.id, done_at: row.done_at, level: levelOf(row.done_full), note: "already done; level updated" };
        }
        const { done_full, ...row } = must(
          await db
            .from("tasks")
            .update({ done_at: now, updated_at: now, ...(w.value !== undefined && { done_full: w.value }) })
            .eq("id", task_id)
            .select()
            .single(),
        ) as Task;
        return { ...row, level: levelOf(done_full), ...(note && { note }) };
      }),
  );

  server.registerTool(
    "add_planned_session",
    {
      title: "Plan a session",
      description:
        "Plan a timeblock for a category. Times are ISO 8601 with an offset, or wall-clock 'YYYY-MM-DDTHH:MM' in the user's timezone (see list_categories). Optionally assign tasks; their minutes are split when the session starts. Text reminders, if set up, cover it like any other block. If the user's blocks come from a Google calendar they picked in Settings, it's always added there, and nothing is planned if that fails. Otherwise it goes on their primary Google Calendar if they connected it (add_to_google_calendar: false to skip), and the session is saved either way: the result's google_calendar has the event id and link, or why it couldn't be added.",
      inputSchema: z.object({
        category: z.string().describe("Category id or name"),
        starts_at: z.string(),
        ends_at: z.string(),
        label: z.string().max(80).optional(),
        task_ids: z.array(z.string()).max(8).optional(),
        add_to_google_calendar: z.boolean().default(true),
      }),
    },
    ({ category, starts_at, ends_at, label, task_ids, add_to_google_calendar }) =>
      run(async () => {
        const cat = await findCategory(db, category);
        const [s, e] = [await instant(db, starts_at), await instant(db, ends_at)];
        const minutes = (Date.parse(e) - Date.parse(s)) / 6e4;
        if (minutes < 15) throw new Error("A session needs at least 15 minutes between starts_at and ends_at.");
        if (minutes > 8 * 60) throw new Error("A session can be at most 8 hours.");
        const tasks = task_ids?.length ? (must(await db.from("tasks").select("id, title, category_id").in("id", task_ids)) as Task[]) : [];
        const plan: PlanItem[] = tasks.map((t) => ({ task_id: t.id, task_title: t.title, category_id: t.category_id, minutes: 0, suggested: 0 }));
        const calendarId = await blockCalendar();
        const overlaps = must(
          await db.from("planned_sessions").select("id, starts_at, ends_at, status").lt("starts_at", e).gt("ends_at", s).not("status", "in", "(skipped,missed)"),
        ) as PlannedSession[];
        let row = must(await db.from("planned_sessions").insert({ category_id: cat.id, starts_at: s, ends_at: e, label: label ?? "", plan }).select().single()) as PlannedSession;
        const tz = await timezone(db);
        let google_calendar: Record<string, unknown> | undefined;
        if (add_to_google_calendar || calendarId) {
          google_calendar = await toCalendar({
            title: label || cat.name,
            description: ["Planned in Cadence", ...tasks.map((t) => `• ${t.title}`)].join("\n"),
            start: s,
            end: e,
            timeZone: tz,
            source: `planned_session:${row.id}`,
          }, calendarId);
          if (calendarId && google_calendar.error) {
            await db.from("planned_sessions").delete().eq("id", row.id);
            throw new Error(`Not planned: it couldn't be added to Google Calendar, where the user's blocks come from. ${google_calendar.error}`);
          }
          // Kept on the block so the Week page doesn't show it twice. Projects without the column (google.sql not re-run) skip it.
          if (typeof google_calendar.event_id === "string") {
            const u = await db.from("planned_sessions").update({ google_event_id: google_calendar.event_id }).eq("id", row.id).select().single();
            if (!u.error) row = u.data as PlannedSession;
            else if (!missingColumn(u.error, "google_event_id")) console.error("Saving google_event_id failed", u.error);
          }
        }
        return {
          planned: row,
          starts: localTime(tz, s),
          ends: localTime(tz, e),
          ...(overlaps.length ? { warning: `Overlaps ${overlaps.length} other planned session(s): ${overlaps.map((o) => localTime(tz, o.starts_at)).join(", ")}` } : {}),
          ...(google_calendar && { google_calendar }),
        };
      }),
  );

  server.registerTool(
    "move_planned_session",
    {
      title: "Move a planned session",
      description:
        "Move a timeblock to a new time (get its id from list_planned_sessions). Times are ISO 8601 with an offset, or wall-clock 'YYYY-MM-DDTHH:MM' in the user's timezone. It keeps its length unless ends_at is given. A missed or skipped session stays on record as it was, and a new block is planned at the new time. Its text reminders go out again, and its Google Calendar event moves too: google_calendar says how that went. The session is moved either way, unless the user's blocks come from a Google calendar they picked in Settings, which has the last word. Overlaps with other Cadence blocks are allowed and reported.",
      inputSchema: z.object({ planned_id: z.uuid(), starts_at: z.string(), ends_at: z.string().optional() }),
    },
    ({ planned_id, starts_at, ends_at }) =>
      run(async () => {
        const [s, e] = [await instant(db, starts_at), ends_at ? await instant(db, ends_at) : null];
        const { block, new_block, overlaps } = await action<{ block: ActionBlock; new_block: boolean; overlaps: ActionBlock[] }>(db, "cadence_move_session", {
          p_id: planned_id, p_starts: s, p_ends: e,
        });
        const tz = await timezone(db);
        const [starts, ends] = [localTime(tz, block.starts_at), localTime(tz, block.ends_at)];
        const calendarId = await blockCalendar();
        const google_calendar = block.google_event_id
          ? await onCalendar(() => updateEvent(db, creds, block.google_event_id!, { start: block.starts_at, end: block.ends_at, timeZone: tz }, opts.fetch, undefined, calendarId))
          : undefined;
        if (calendarId && google_calendar && "error" in google_calendar) {
          await db.from("planned_sessions").update({ calendar_hold: null }).eq("id", block.id); // the next sync puts it back
          throw new Error(`Not moved: Google Calendar, where the user's blocks come from, didn't take the new time. ${google_calendar.error}`);
        }
        return {
          message: new_block ? `Planned a new ${nameOf(block)} session for ${starts}. The old one stays on record.` : `Moved ${nameOf(block)} to ${starts}.`,
          planned_id: block.id,
          starts,
          ends,
          ...(overlaps.length && { warning: `Overlaps ${overlaps.map((o) => `${nameOf(o)} (${localTime(tz, o.starts_at)})`).join(", ")}` }),
          ...(google_calendar && { google_calendar }),
        };
      }),
  );

  server.registerTool(
    "start_planned_session",
    {
      title: "Start a planned session",
      description:
        "Start the timer on a planned session. Only call this when the user says they are starting now, never on their behalf or ahead of time. It uses the tasks assigned to the block, else its category's most pressing ones, split over the minutes left; the planned end doesn't move, so starting late makes it shorter. It then runs by itself with Cadence closed and ends on time. Refused when another session is running or less than 15 minutes are left.",
      inputSchema: z.object({ planned_id: z.uuid() }),
    },
    ({ planned_id }) =>
      run(async () => {
        const found = must(await db.from("planned_sessions").select("id, category_id, starts_at, ends_at, plan").eq("id", planned_id)) as PlannedSession[];
        if (!found.length) throw new Error("There is no planned session with that id.");
        const { open, ctx } = await loadPlanning(db);
        const r = await action<{ session_id: string; block: ActionBlock; minutes: number; ends_at: string; blocks: PlanItem[] }>(db, "cadence_start_session", {
          p_id: planned_id, p_blocks: startBlocks(found[0], open, ctx), p_source: "claude",
        });
        const ends = localTime(await timezone(db), r.ends_at);
        return {
          message: `Started ${nameOf(r.block)} for ${r.minutes} minutes, until ${ends}.`,
          session_id: r.session_id,
          ends,
          blocks: r.blocks.map((b) => ({ task_id: b.task_id, title: b.task_title, minutes: b.minutes })),
        };
      }),
  );

  server.registerTool(
    "skip_planned_session",
    {
      title: "Skip a planned session",
      description:
        "Skip a planned session, or one missed earlier today, with the user's reason. The reason is required and goes in their records and Google Sheet: ask for it, and never invent one. To do it at another time instead, use move_planned_session.",
      inputSchema: z.object({ planned_id: z.uuid(), reason: z.string().trim().min(1).max(200).describe("In the user's own words") }),
    },
    ({ planned_id, reason }) =>
      run(async () => {
        const { block } = await action<{ block: ActionBlock }>(db, "cadence_skip_session", { p_id: planned_id, p_reason: reason });
        return { message: `Skipped ${nameOf(block)} at ${localTime(await timezone(db), block.starts_at)}: ${reason}`, planned_id: block.id };
      }),
  );

  server.registerTool(
    "finish_session",
    {
      title: "Finish the session",
      description:
        "End the running session now and log the time spent. Call it only when the user says they're done. With minutes, the session's real total: it also lowers what was logged, or corrects the last session if none is running and it ended today. Minutes only go down, and only out of the last timed block. It doesn't mark tasks done: use complete_task for that.",
      inputSchema: z.object({ minutes: z.number().int().min(0).max(480).optional().describe("The session's real total, if it was less than the timer says") }),
    },
    ({ minutes }) =>
      run(async () => {
        const r = await action<{ session_id: string; minutes: number; was_running: boolean; category: string | null; note?: string }>(db, "cadence_finish_session", {
          p_session: null, p_minutes: minutes ?? null,
        });
        return {
          message: `${r.was_running ? "Finished" : "Corrected"} ${r.category ?? "the session"}: ${r.minutes} minutes logged.`,
          session_id: r.session_id,
          minutes: r.minutes,
          ...(r.note && { note: r.note }),
        };
      }),
  );

  server.registerTool(
    "add_note",
    {
      title: "Add a note",
      description: "File a pro (what worked) and/or delta (what to change) under a category. It comes back the next time the user picks a task there. Saved with source 'claude'.",
      inputSchema: z.object({
        category: z.string().describe("Category id or name"),
        pro: z.string().trim().max(1000).optional(),
        delta: z.string().trim().max(1000).optional(),
        task_id: z.string().optional(),
        pinned: z.boolean().default(false),
      }),
    },
    ({ category, pro, delta, task_id, pinned }) =>
      run(async () => {
        if (!pro && !delta) throw new Error("Give a pro, a delta, or both.");
        const cat = await findCategory(db, category);
        const task = task_id ? ((must(await db.from("tasks").select("id, title").eq("id", task_id)) as Task[])[0] ?? null) : null;
        if (task_id && !task) throw new Error(`No task ${task_id}.`);
        return must(
          await db
            .from("notes")
            .insert({ category_id: cat.id, task_id: task?.id ?? null, task_title: task?.title ?? "", pro: pro || null, delta: delta || null, pinned, source: "claude" })
            .select()
            .single(),
        );
      }),
  );

  return server;
}
