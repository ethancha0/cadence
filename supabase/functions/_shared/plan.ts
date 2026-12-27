// Which tasks a session gets, and how its minutes are split: the server's version of splitFor in lib/store.tsx.
// suggest_split and starting a block both use it, so they agree. No npm: imports, so `node --test` can load it.
import { byDueThenPriority } from "../../../lib/format.ts";
import { computeSplit, type SplitContext, type SplitItem } from "../../../lib/split.ts";
import type { PlanItem, PlannedSession, Task } from "../../../lib/types.ts";

// The supabase-js client, typed loosely so this file needs no npm: import.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Db = { from(table: string): any };

const MIN_BLOCK = 10; // computeSplit's shortest block

/** The most pressing open tasks, of one category or all: 1–4 of them by length, as Plan & start picks. */
export function topTasks(open: Task[], minutes: number, categoryId: string | null): Task[] {
  return open
    .filter((t) => !t.done_at && (!categoryId || t.category_id === categoryId))
    .sort(byDueThenPriority)
    .slice(0, Math.min(4, Math.max(1, Math.floor(minutes / 35))));
}

/** Minutes a block still has before its planned end, floored to 5 (its full length if it hasn't started). As in lib/store.tsx. */
export function minutesLeft(p: Pick<PlannedSession, "starts_at" | "ends_at">, now = Date.now()): number {
  const from = Math.max(now, Date.parse(p.starts_at));
  return Math.max(0, Math.floor((Date.parse(p.ends_at) - from) / 6e4 / 5) * 5);
}

/**
 * The timed blocks a planned session starts with: its saved split if that still fits, else its assigned tasks, else its
 * category's top ones. Unlike the app, blocks that don't fit before the planned end are dropped, least pressing first.
 * Empty when there are no open tasks: cadence_start_session() then makes one timed block for the category.
 */
export function startBlocks(p: Pick<PlannedSession, "category_id" | "plan" | "starts_at" | "ends_at">, open: Task[], ctx: SplitContext, now = Date.now()): PlanItem[] {
  const minutes = minutesLeft(p, now);
  const byId = new Map(open.map((t) => [t.id, t]));
  const assigned = p.plan.flatMap((i) => {
    const t = i.task_id ? byId.get(i.task_id) : undefined;
    return t ? [{ item: i, task: t }] : [];
  });
  const saved = assigned.filter((a) => a.item.minutes > 0);
  if (saved.length && saved.reduce((a, x) => a + x.item.minutes, 0) <= minutes) {
    return saved.map(({ item, task }) => ({ task_id: task.id, task_title: task.title, category_id: task.category_id, minutes: item.minutes, suggested: item.suggested }));
  }
  let tasks = assigned.length ? assigned.map((a) => a.task) : p.category_id ? topTasks(open, minutes, p.category_id) : [];
  let split: SplitItem<Task>[] = computeSplit(tasks, minutes, ctx);
  while (split.length > 1 && (tasks.length * MIN_BLOCK > minutes || split.reduce((a, s) => a + s.minutes, 0) > minutes)) {
    tasks = split.slice(0, -1).map((s) => s.task);
    split = computeSplit(tasks, minutes, ctx);
  }
  return split.map((s) => ({ task_id: s.task.id, task_title: s.task.title, category_id: s.task.category_id, minutes: s.minutes, suggested: s.suggested }));
}

const rows = <T>(r: { data: T[] | null; error: { message: string } | null }): T[] => {
  if (r.error) throw new Error(r.error.message);
  return r.data ?? [];
};

/**
 * The open tasks and the context computeSplit weighs them by: the last finished session's minutes per category, and
 * days since each category was touched. A service-role client must pass `userId`; a signed-in one sees only its own rows.
 */
export async function loadPlanning(db: Db, userId?: string): Promise<{ open: Task[]; ctx: SplitContext }> {
  const from = (table: string, cols: string) => {
    const q = db.from(table).select(cols);
    return userId ? q.eq("user_id", userId) : q;
  };
  const [tasks, sessions, ended] = await Promise.all([
    from("tasks", "*").is("done_at", null),
    from("sessions", "id, planned_minutes").not("ended_at", "is", null).order("started_at", { ascending: false }).limit(1),
    from("session_blocks", "session_id, category_id, spent_seconds, ended_at").not("ended_at", "is", null),
  ]);
  const open = rows<Task>(tasks);
  const last = rows<{ id: string; planned_minutes: number }>(sessions)[0];
  const alloc: Record<string, number> = {};
  const touched = new Map<string, string>();
  for (const b of rows<{ session_id: string; category_id: string; spent_seconds: number; ended_at: string }>(ended)) {
    if (last && b.session_id === last.id) alloc[b.category_id] = (alloc[b.category_id] ?? 0) + Math.round(b.spent_seconds / 60);
    if ((touched.get(b.category_id) ?? "") < b.ended_at) touched.set(b.category_id, b.ended_at);
  }
  return {
    open,
    ctx: {
      lastSession: last ? { planned_minutes: last.planned_minutes, alloc } : null,
      daysSinceTouched: (id) => {
        const t = touched.get(id);
        return t ? Math.max(0, Math.floor((Date.now() - Date.parse(t)) / 864e5)) : null;
      },
    },
  };
}
