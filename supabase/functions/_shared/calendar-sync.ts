// Blocks from Google Calendar: copies the calendar picked in Settings (day_settings.block_calendar) into planned_sessions,
// which reminders, replies, the Sheet, the Claude connector and the app all read. cadence_sync_calendar_as() in
// supabase/session-actions.sql has the rules for what changes. Runs with the service role. No npm: imports, so
// `node --test` can load it.
import type { Named } from "../../../lib/when.ts";
import { type Creds, GCalError, listEvents, type TimedEvent } from "./gcal.ts";

// The supabase-js client, typed loosely so this file needs no npm: import.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Db = { from(table: string): any; rpc(fn: string, args: Record<string, unknown>): any };

const DAYS_AHEAD = 14; // replies look at most 8 days ahead
const HOURS_BACK = 7 * 24 + 2; // a week, so a block can still be colored as not done a few days later

/**
 * The colors that mean "didn't do it, needs a new time": the reddish ones. Flamingo (4), Tomato (11) and Google's newer
 * colors, such as Radicchio and Cherry Blossom, which can't be told apart here. Any other color is like the normal one.
 */
const REDO_COLORS = new Set(["4", "11", "label"]);

const wordsOf = (s: string) => s.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
const contains = (words: string[], part: string[]) => words.findIndex((_, i) => part.every((w, k) => words[i + k] === w));

/**
 * The category an event's title means. The same title as an earlier block has that block's category. Else the title has the
 * category's whole name in it ("Bass practice", "UCI classes + second brain"): the first one named, and of those the longest.
 */
export function eventCategory(title: string, categories: Named[], earlier: Map<string, string>): string | null {
  const known = earlier.get(title.trim().toLowerCase());
  if (known && categories.some((c) => c.id === known)) return known;
  const words = wordsOf(title);
  const named = categories
    .map((c) => ({ id: c.id, part: wordsOf(c.name) }))
    .filter((c) => c.part.length)
    .map((c) => ({ ...c, at: contains(words, c.part) }))
    .filter((c) => c.at >= 0)
    .sort((a, b) => a.at - b.at || b.part.length - a.part.length);
  return named[0]?.id ?? null;
}

const rows = async <T>(q: PromiseLike<{ data: unknown; error: { message: string } | null }>): Promise<T[]> => {
  const { data, error } = await q;
  if (error) throw new Error(error.message);
  return (data ?? []) as T[];
};

async function syncOne(db: Db, creds: Creds, d: { user_id: string; calendar: string; as_of: string }, f: typeof fetch): Promise<boolean> {
  const now = Date.now();
  const until = new Date(now + DAYS_AHEAD * 864e5);
  let events: TimedEvent[] = [];
  let failed: string | null = null;
  try {
    events = await listEvents(db, creds, d.calendar, new Date(now - HOURS_BACK * 36e5), until, f, d.user_id);
  } catch (e) {
    failed = e instanceof GCalError ? e.message : "Couldn't reach Google Calendar.";
    console.error("Reading the block calendar failed", e instanceof GCalError ? e.code : e);
  }
  const [categories, before] = failed ? [[], []] : await Promise.all([
    rows<Named>(db.from("categories").select("id, name").eq("user_id", d.user_id).eq("archived", false).order("position", { ascending: true })),
    rows<{ label: string; category_id: string }>(
      db.from("planned_sessions").select("label, category_id").eq("user_id", d.user_id).not("category_id", "is", null).order("starts_at", { ascending: false }).limit(500),
    ),
  ]);
  const earlier = new Map<string, string>();
  for (const b of before) {
    const label = b.label.trim().toLowerCase();
    if (label && !earlier.has(label)) earlier.set(label, b.category_id); // the latest one wins
  }
  const { error } = await db.rpc("cadence_sync_calendar_as", {
    uid: d.user_id, p_calendar: d.calendar, p_as_of: d.as_of, p_until: until.toISOString(), p_error: failed,
    p_events: events.map((e) => ({
      id: e.id, title: e.title, starts_at: e.starts_at, ends_at: e.ends_at, category_id: eventCategory(e.title, categories, earlier),
      redo: REDO_COLORS.has(e.color ?? ""),
      planned_id: /^planned_session:([0-9a-f-]{36})$/.exec(e.source ?? "")?.[1] ?? null,
    })),
  });
  if (error) throw new Error(error.message);
  return !failed;
}

/**
 * Brings blocks up to date: one user's now, or without `userId`, everyone's who is due. "off": no calendar was picked, so
 * blocks are planned in Cadence. "failed": the blocks are as they were at the last reading. Never throws.
 */
export async function syncBlocks(db: Db, creds: Creds, f: typeof fetch = fetch, userId?: string): Promise<"off" | "ok" | "failed"> {
  try {
    const { data, error } = await db.rpc("cadence_calendar_due", { p_user: userId ?? null });
    if (error?.code === "PGRST202" || error?.code === "42883") return "off"; // the SQL from before this existed
    if (error) throw new Error(error.message);
    const due = (data ?? []) as { user_id: string; calendar: string; as_of: string }[];
    if (!due.length) return "off";
    const done = await Promise.all(due.map((d) => syncOne(db, creds, d, f)));
    return done.every(Boolean) ? "ok" : "failed";
  } catch (e) {
    console.error("Syncing blocks from Google Calendar failed", e instanceof Error ? e.message : e);
    return "failed";
  }
}
