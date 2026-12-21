// Full or Minimum: how a done task logs to the Google Sheet (tasks.done_full: true = Full, false = Minimum, null = not
// said, which logs Minimum unless the day's minutes reach the category's sheet_full_minutes). Mirrors setTaskDone in
// lib/store.tsx: the level is kept only for tasks in a category that syncs to the Sheet. No npm: imports, so
// `node --test` can load it (level.test.ts).

export const LEVELS = ["minimum", "full"] as const;
export type Level = (typeof LEVELS)[number];

export const levelOf = (doneFull: boolean | null | undefined): Level | null => (doneFull == null ? null : doneFull ? "full" : "minimum");

/** `level`, or the older `full` flag, as a level. Both given and disagreeing is a mistake worth flagging. */
export function requested(level: Level | undefined, full: boolean | undefined): Level | undefined {
  const fromFull = full === undefined ? undefined : full ? "full" : "minimum";
  if (level && fromFull && level !== fromFull) throw new Error(`level "${level}" and full: ${full} disagree. Give just level.`);
  return level ?? fromFull;
}

export interface Write {
  /** The done_full to write; undefined leaves the column alone (so projects without it keep working). */
  value?: boolean | null;
  note?: string;
}

const NOT_SYNCED = "This category doesn't sync to the Google Sheet, so the level isn't kept.";

/**
 * Completing a task. With no level asked for, a level set when it was added (add_task) stands; with neither, nothing
 * is written, exactly as before levels existed.
 */
export function onComplete(o: { synced: boolean; level?: Level; stored: boolean | null | undefined }): Write {
  const stored = o.stored ?? null;
  if (!o.synced) return { ...(stored !== null && { value: null }), ...(o.level && { note: NOT_SYNCED }) };
  const want = o.level ? o.level === "full" : stored;
  return want !== stored ? { value: want } : {};
}

/** Adding a task: the level it logs at when it's completed without one. */
export function onAdd(o: { synced: boolean; level?: Level }): Write {
  if (!o.level) return {};
  return o.synced ? { value: o.level === "full" } : { note: NOT_SYNCED };
}

/** Postgres's "undefined column", or PostgREST's "not in the schema cache": a project that hasn't re-run sheet-sync.sql. */
export const missingColumn = (e: { code?: string; message?: string } | null, column = "done_full") =>
  Boolean(e && (e.code === "42703" || e.code === "PGRST204" || new RegExp(column).test(e.message ?? "")));
