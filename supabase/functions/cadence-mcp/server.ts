// Cadence's MCP tools. index.ts serves them; every call runs as the signed-in user, so RLS applies.
import { McpServer } from "npm:@modelcontextprotocol/server@^2.6.0";
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { z } from "npm:zod@^4.3.6";
import { byDueThenPriority } from "../../../lib/format.ts";
import { computeSplit } from "../../../lib/split.ts";
import type { Category, Note, PlanItem, PlannedSession, Task } from "../../../lib/types.ts";

export type Db = SupabaseClient;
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

/** Tools, registered on a fresh server per request (Edge Functions are stateless). */
export function cadenceServer(db: Db): McpServer {
  const server = new McpServer({ name: "cadence", version: "1.0.0" });
  const run = (fn: () => Promise<unknown>) => fn().then(ok, (e) => fail(e instanceof Error ? e.message : String(e)));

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
      description: "The user's to-dos: open ones by default, sorted by due date then priority. Filter by category (id or name) or status.",
      inputSchema: z.object({
        status: z.enum(["open", "done", "all"]).default("open"),
        category: z.string().optional().describe("Category id or name"),
        limit: z.number().int().min(1).max(200).default(50),
      }),
      annotations: { readOnlyHint: true },
    },
    ({ status, category, limit }) =>
      run(async () => {
        let q = db.from("tasks").select("id, category_id, title, priority, due_date, done_at, created_at");
        if (category) q = q.eq("category_id", (await findCategory(db, category)).id);
        if (status === "open") q = q.is("done_at", null);
        if (status === "done") q = q.not("done_at", "is", null).order("done_at", { ascending: false });
        const tasks = must(await q.limit(status === "open" ? 1000 : limit)) as Task[];
        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        return (status === "open" ? [...tasks].sort(byDueThenPriority) : tasks).slice(0, limit).map((t) => ({ ...t, category: cats.get(t.category_id) ?? null }));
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
        const open = must(await db.from("tasks").select("*").is("done_at", null)) as Task[];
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
          chosen = open.filter((t) => !cat || t.category_id === cat).sort(byDueThenPriority).slice(0, Math.min(4, Math.max(1, Math.floor(minutes / 35))));
        }
        if (!chosen.length) throw new Error("No open tasks to split.");

        // The same context the Plan page builds: the last finished session's minutes per category, and days since each category was touched.
        const last = must(await db.from("sessions").select("id, planned_minutes").not("ended_at", "is", null).order("started_at", { ascending: false }).limit(1)) as { id: string; planned_minutes: number }[];
        const blocks = must(await db.from("session_blocks").select("session_id, category_id, spent_seconds, ended_at").not("ended_at", "is", null)) as {
          session_id: string; category_id: string; spent_seconds: number; ended_at: string;
        }[];
        const alloc: Record<string, number> = {};
        const touched = new Map<string, string>();
        for (const b of blocks) {
          if (last[0] && b.session_id === last[0].id) alloc[b.category_id] = (alloc[b.category_id] ?? 0) + Math.round(b.spent_seconds / 60);
          if ((touched.get(b.category_id) ?? "") < b.ended_at) touched.set(b.category_id, b.ended_at);
        }
        const cats = new Map((must(await db.from("categories").select("id, name")) as Category[]).map((c) => [c.id, c.name]));
        const split = computeSplit(chosen, minutes, {
          lastSession: last[0] ? { planned_minutes: last[0].planned_minutes, alloc } : null,
          daysSinceTouched: (cid) => {
            const t = touched.get(cid);
            return t ? Math.max(0, Math.floor((Date.now() - Date.parse(t)) / 864e5)) : null;
          },
        });
        return split.map((s, i) => ({ block: i + 1, task_id: s.task.id, task: s.task.title, category: cats.get(s.task.category_id) ?? null, minutes: s.minutes, why: s.reason }));
      }),
  );

  // ---------- write ----------

  server.registerTool(
    "add_task",
    {
      title: "Add a task",
      description: "Add a to-do to a category.",
      inputSchema: z.object({
        title: z.string().trim().min(1).max(300),
        category: z.string().describe("Category id or name"),
        priority: z.enum(["high", "medium", "low"]).default("medium"),
        due_date: day.optional().describe("YYYY-MM-DD"),
      }),
    },
    ({ title, category, priority, due_date }) =>
      run(async () => {
        const cat = await findCategory(db, category);
        return must(await db.from("tasks").insert({ title, category_id: cat.id, priority, due_date: due_date ?? null }).select().single());
      }),
  );

  server.registerTool(
    "complete_task",
    {
      title: "Complete a task",
      description:
        "Mark a to-do done (it then counts toward the day, like ticking it off in Cadence). If its category syncs to the Google Sheet, say whether the user finished it (full: true, logged as a Full session) or did part of it (full: false, Minimum). Ask the user if you can't tell.",
      inputSchema: z.object({
        task_id: z.string(),
        full: z.boolean().optional().describe("For Sheet-synced categories: true = finished (Full), false = did part (Minimum)"),
      }),
      annotations: { idempotentHint: true },
    },
    ({ task_id, full }) =>
      run(async () => {
        const rows = must(await db.from("tasks").select("id, done_at").eq("id", task_id)) as Task[];
        if (!rows.length) throw new Error(`No task ${task_id}.`);
        if (rows[0].done_at) return { ...rows[0], note: "already done" };
        const now = new Date().toISOString();
        return must(
          await db
            .from("tasks")
            .update({ done_at: now, updated_at: now, ...(full !== undefined && { done_full: full }) })
            .eq("id", task_id)
            .select()
            .single(),
        );
      }),
  );

  server.registerTool(
    "add_planned_session",
    {
      title: "Plan a session",
      description:
        "Put a timeblock for a category on the Week page. Times are ISO 8601 with an offset, or wall-clock 'YYYY-MM-DDTHH:MM' in the user's timezone (see list_categories). Optionally assign tasks; their minutes are split when the session starts. Discord reminders, if set up, cover it like any other block.",
      inputSchema: z.object({
        category: z.string().describe("Category id or name"),
        starts_at: z.string(),
        ends_at: z.string(),
        label: z.string().max(80).optional(),
        task_ids: z.array(z.string()).max(8).optional(),
      }),
    },
    ({ category, starts_at, ends_at, label, task_ids }) =>
      run(async () => {
        const cat = await findCategory(db, category);
        const [s, e] = [await instant(db, starts_at), await instant(db, ends_at)];
        const minutes = (Date.parse(e) - Date.parse(s)) / 6e4;
        if (minutes < 15) throw new Error("A session needs at least 15 minutes between starts_at and ends_at.");
        if (minutes > 8 * 60) throw new Error("A session can be at most 8 hours.");
        const tasks = task_ids?.length ? (must(await db.from("tasks").select("id, title, category_id").in("id", task_ids)) as Task[]) : [];
        const plan: PlanItem[] = tasks.map((t) => ({ task_id: t.id, task_title: t.title, category_id: t.category_id, minutes: 0, suggested: 0 }));
        const overlaps = must(
          await db.from("planned_sessions").select("id, starts_at, ends_at, status").lt("starts_at", e).gt("ends_at", s).not("status", "in", "(skipped,missed)"),
        ) as PlannedSession[];
        const row = must(await db.from("planned_sessions").insert({ category_id: cat.id, starts_at: s, ends_at: e, label: label ?? "", plan }).select().single());
        const tz = await timezone(db);
        return {
          planned: row,
          starts: localTime(tz, s),
          ends: localTime(tz, e),
          ...(overlaps.length ? { warning: `Overlaps ${overlaps.length} other planned session(s): ${overlaps.map((o) => localTime(tz, o.starts_at)).join(", ")}` } : {}),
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
