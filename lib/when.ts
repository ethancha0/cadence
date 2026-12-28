// Reads a text reply: "GO", "4pm", "skip too tired", "bass 8:30, leetcode 2". Pure, no React and no server APIs, so the
// tests run it directly. What each command does is in supabase/functions/_shared/replies.ts.

/** The user's zone, and the hours a bare "4" is taken to mean. "HH:MM" or "HH:MM:SS". */
export interface Hours {
  timezone: string;
  dayStart: string;
  windDown: string;
}

export interface Named {
  id: string;
  name: string;
}

export interface PlanLine {
  /** What was typed, for saying which one isn't known. */
  name: string;
  category: Named | null;
  /** "past": it named a time today that's gone. */
  at: Date | "past";
}

/** `block` is a planned session's id. Only understand.ts sets it, along with a move's or a plan's `minutes`. */
export type Command =
  | { do: "go"; category?: Named; block?: string }
  | { do: "move"; at: Date | "past"; category?: Named; block?: string; minutes?: number }
  /** Push it back by this long. */
  | { do: "later"; minutes: number }
  /** `rest` is everything after SKIP, in case the leading word wasn't meant as a category. */
  | { do: "skip"; category?: Named; block?: string; reason?: string; rest?: string }
  | { do: "done"; minutes?: number }
  | { do: "minutes"; minutes: number; category?: Named; block?: string }
  /** `add`: always a new block, even for a category that has one. `minutes`: how long. */
  | { do: "plan"; lines: PlanLine[]; add?: boolean; minutes?: number }
  | { do: "shorter" | "drop"; category?: Named }
  /** To-dos, not blocks: a new due date ("YYYY-MM-DD"), ticked off, or only `reason` kept as a note. From understand.ts. */
  | { do: "tasks"; tasks: { id: string; title: string; category_id: string }[]; day?: string; done?: boolean; reason?: string }
  /** Sets time aside for to-dos: a new block at `at`, or a `block` that's already there. From understand.ts. */
  | { do: "timeblock"; tasks: { id: string; title: string; category_id: string }[]; at: Date; minutes?: number }
  | { do: "timeblock"; tasks: { id: string; title: string; category_id: string }[]; block: string }
  | { do: "pause"; days: number }
  | { do: "same" | "today" | "resume" | "help" | "ignore" };

export interface ReplyContext {
  now: Date;
  hours: Hours;
  categories: Named[];
  /** What the last text asked for: a skip reason, or the session's real minutes. */
  asked?: "reason" | "minutes";
}

export const SKIP_REASONS = ["Plans changed", "Something urgent", "Too tired"];

// ---------- clock ----------

const MINUTE = 6e4;
const DAY = 864e5;

const formats = new Map<string, Intl.DateTimeFormat>();
/** The wall clock in `tz` at `t`, as if it were UTC. */
function wall(tz: string, t: number): number {
  let f = formats.get(tz);
  if (!f) {
    f = new Intl.DateTimeFormat("en-US", {
      timeZone: tz, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric",
    });
    formats.set(tz, f);
  }
  const p = Object.fromEntries(f.formatToParts(t).map((x) => [x.type, Number(x.value)]));
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
}
const offset = (tz: string, t: number) => wall(tz, t) - Math.floor(t / 1000) * 1000;

/** The instants when the clock in `tz` reads `naive`: two when the clocks go back over it. Skipped by the clocks: moved on, as Postgres does. */
function instants(tz: string, naive: number): number[] {
  const offsets = [...new Set([offset(tz, naive - DAY), offset(tz, naive + DAY)])];
  const hits = offsets.map((o) => naive - o).filter((t) => t + offset(tz, t) === naive);
  return hits.length ? hits.sort((a, b) => a - b) : [naive - Math.min(...offsets)];
}

/** The instant of a local "YYYY-MM-DDTHH:MM", or null if it isn't one. */
export function localInstant(tz: string, local: string): Date | null {
  const naive = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/.test(local) ? Date.parse(`${local}:00Z`) : NaN;
  return Number.isNaN(naive) ? null : new Date(instants(tz, naive)[0]);
}

/** An instant as a local "YYYY-MM-DDTHH:MM". */
export const localStamp = (tz: string, at: Date) => new Date(wall(tz, at.getTime())).toISOString().slice(0, 16);

const midnight = (naive: number) => Math.floor(naive / DAY) * DAY;
const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

/** The user's day `days` from the one `at` falls in, YYYY-MM-DD. */
export function localDate(tz: string, at: Date, days = 0): string {
  return new Date(midnight(wall(tz, at.getTime())) + days * DAY).toISOString().slice(0, 10);
}

/** When the user's day `days` from the one `at` falls in begins. */
export function dayBegins(tz: string, at: Date, days = 0): Date {
  return new Date(instants(tz, midnight(wall(tz, at.getTime())) + days * DAY)[0]);
}

/** "4:00-4:30 PM", with the day in front unless it's today: "tomorrow 9:00-10:00 AM". Plain characters only, for SMS. */
export function sayRange(tz: string, start: Date, end: Date, now: Date): string {
  const [s, e] = [wall(tz, start.getTime()), wall(tz, end.getTime())];
  const clock = (n: number) => `${new Date(n).getUTCHours() % 12 || 12}:${String(new Date(n).getUTCMinutes()).padStart(2, "0")}`;
  const half = (n: number) => (new Date(n).getUTCHours() >= 12 ? "PM" : "AM");
  return `${sayDay(tz, start, now)}${clock(s)}${half(s) === half(e) ? "" : ` ${half(s)}`}-${clock(e)} ${half(e)}`;
}

/** "4:00 PM" */
export function sayClock(tz: string, at: Date): string {
  const d = new Date(wall(tz, at.getTime()));
  return `${d.getUTCHours() % 12 || 12}:${String(d.getUTCMinutes()).padStart(2, "0")} ${d.getUTCHours() >= 12 ? "PM" : "AM"}`;
}

/** A local "YYYY-MM-DD" as "today", "tomorrow", "Friday" (within a week) or "Jan 9". `today` is one too. */
export function sayDate(day: string, today: string): string {
  const at = Date.parse(day);
  const days = Math.round((at - Date.parse(today)) / DAY);
  if (days === 0) return "today";
  if (days === 1) return "tomorrow";
  return new Intl.DateTimeFormat("en-US", { timeZone: "UTC", ...(days > 1 && days < 7 ? { weekday: "long" } : { month: "short", day: "numeric" }) }).format(at);
}

/** "", "tomorrow ", "yesterday ", "Fri " or "Fri Jan 9 ". */
function sayDay(tz: string, at: Date, now: Date): string {
  const w = wall(tz, at.getTime());
  const days = (midnight(w) - midnight(wall(tz, now.getTime()))) / DAY;
  if (days === 0) return "";
  if (days === 1) return "tomorrow ";
  if (days === -1) return "yesterday ";
  const d = new Date(w);
  return `${WEEKDAYS[d.getUTCDay()]}${days > 0 && days < 7 ? "" : ` ${MONTHS[d.getUTCMonth()]} ${d.getUTCDate()}`} `;
}

const minuteOfDay = (hhmm: string) => {
  const [h, m] = hhmm.split(":").map(Number);
  return h * 60 + m;
};

/** Minutes after midnight that a typed time can mean. `bare`: it didn't say AM or PM. */
function clockTime(s: string): { minutes: number[]; bare: boolean } | null {
  if (s === "noon") return { minutes: [720], bare: false };
  if (s === "midnight") return { minutes: [0], bare: false };
  const m = /^(\d{1,2})(?::([0-5]\d))? ?(am|pm|a|p)?$/.exec(s) ?? /^(\d{1,2})([0-5]\d) ?(am|pm)$/.exec(s);
  if (!m) return null;
  const h = Number(m[1]), min = Number(m[2] ?? 0);
  if (m[3]) return h >= 1 && h <= 12 ? { minutes: [(h % 12) * 60 + min + (m[3][0] === "p" ? 720 : 0)], bare: false } : null;
  if (h > 23) return null;
  // 16:30 and 08:30 are 24-hour times.
  if (h > 12 || h === 0 || m[1].length === 2 && m[1][0] === "0") return m[2] ? { minutes: [h * 60 + min], bare: false } : null;
  return { minutes: [(h % 12) * 60 + min, (h % 12) * 60 + min + 720], bare: true };
}

/**
 * The next time `raw` can mean: "4pm", "4:30", "tomorrow 9am", "fri at 2". A bare "4" is the next one inside the day's
 * hours. "past" when it named today and that's gone; null when it isn't a time.
 */
export function parseWhen(raw: string, now: Date, hours: Hours): Date | "past" | null {
  const s = tidy(raw).replace(/^(?:move )?(?:it )?(?:to |at |@ ?)/, "").replace(/^move /, "");
  const day = "(today|tonight|tomorrow|tmrw|tmr|sun(?:day)?|mon(?:day)?|tue(?:s|sday)?|wed(?:nesday)?|thu(?:r|rs|rsday)?|fri(?:day)?|sat(?:urday)?)";
  const m = new RegExp(`^(?:on )?${day},? (?:at |@ ?)?(.+)$`).exec(s);
  const n = m ? null : new RegExp(`^(.+?),? (?:on )?${day}$`).exec(s);
  const word = m?.[1] ?? n?.[2];
  const time = clockTime(m?.[2] ?? n?.[1] ?? s);
  if (!time) return null;

  const { timezone: tz } = hours;
  const today = midnight(wall(tz, now.getTime()));
  const weekday = word ? WEEKDAYS.findIndex((d) => word.startsWith(d.toLowerCase())) : -1;
  const days = !word ? [0, 1, 2] : /^to(day|night)$/.test(word) ? [0] : word[0] === "t" && /^(tom|tm)/.test(word) ? [1]
    : [0, 1, 2, 3, 4, 5, 6, 7].filter((i) => new Date(today + i * DAY).getUTCDay() === weekday);

  const from = Math.floor(now.getTime() / MINUTE) * MINUTE; // "4:30" at 4:30:20 still means now
  const next = (minutes: number[]) => {
    const all = days.flatMap((d) => minutes.flatMap((x) => instants(tz, today + d * DAY + x * MINUTE))).filter((t) => t >= from);
    return all.length ? new Date(Math.min(...all)) : null;
  };
  if (!time.bare) return next(time.minutes) ?? "past";
  if (word === "tonight") return next([time.minutes[1]]) ?? "past";
  const [a, b] = [minuteOfDay(hours.dayStart), minuteOfDay(hours.windDown)];
  const inside = time.minutes.filter((x) => (a < b ? x >= a && x < b : x >= a || x < b));
  return (inside.length ? next(inside) : null) ?? next(time.minutes) ?? "past";
}

// ---------- words ----------

const tidy = (s: string) => s.toLowerCase().replace(/\b([ap])\.m\b\.?/g, "$1m").replace(/\s+/g, " ").trim();
const compact = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
const only = <T,>(found: T[]): T | undefined => (found.length === 1 ? found[0] : undefined);

/** A category by its name, ignoring case and spaces, or by the start of it if only one fits. */
export function matchCategory(name: string, categories: Named[]): Named | undefined {
  const n = compact(name);
  if (!n) return undefined;
  return categories.find((c) => compact(c.name) === n) ?? (n.length >= 3 ? only(categories.filter((c) => compact(c.name).startsWith(n))) : undefined);
}

/** A category named by the first words of `s`, whole words only, and what follows it. */
function leadingCategory(s: string, categories: Named[]): { category: Named; rest: string } | null {
  const words = s.split(" ");
  for (let k = words.length; k > 0; k--) {
    const n = compact(words.slice(0, k).join(" "));
    const category = n
      ? categories.find((c) => compact(c.name) === n) ?? (k === 1 ? only(categories.filter((c) => compact(c.name.split(" ")[0]) === n)) : undefined)
      : undefined;
    if (category) return { category, rest: words.slice(k).join(" ") };
  }
  return null;
}

/** "40 min", "1h 30m", "90m" */
function duration(s: string): number | null {
  const m = /^(\d{1,3}) ?(?:m|mins?|minutes?)$/.exec(s);
  if (m) return Number(m[1]);
  const h = /^(\d{1,2}) ?(?:h|hrs?|hours?)(?: ?(\d{1,2}) ?(?:m|mins?|minutes?)?)?$/.exec(s);
  return h ? Number(h[1]) * 60 + Number(h[2] ?? 0) : null;
}

/** "bass 8:30" or "8:30 bass" */
function planLine(s: string, c: ReplyContext): PlanLine | null {
  const words = s.split(" ");
  for (let k = 1; k < words.length; k++) {
    const at = parseWhen(words.slice(k).join(" "), c.now, c.hours);
    if (at) {
      const name = words.slice(0, k).join(" ");
      return { name, category: matchCategory(name, c.categories) ?? null, at };
    }
  }
  for (let k = words.length - 1; k > 0; k--) {
    const at = parseWhen(words.slice(0, k).join(" "), c.now, c.hours);
    const category = at && matchCategory(words.slice(k).join(" "), c.categories);
    if (at && category) return { name: category.name, category, at };
  }
  return null;
}

function planLines(s: string, c: ReplyContext): PlanLine[] | null {
  const parts = s.split(/\s*[,;\n]\s*/).filter(Boolean).map((p) => p.replace(/^and /i, "").replace(/\s+/g, " "));
  const lines = parts.flatMap((p): (PlanLine | null)[] => {
    const whole = planLine(p, c);
    if (whole?.category) return [whole];
    // "bass 8:30 and leetcode 2". Tried second, because a category can have "and" in its name.
    const split = p.split(/ (?:and|&) /i).map((x) => planLine(x, c));
    return split.length > 1 && split.every(Boolean) ? split : [whole];
  });
  return lines.length && lines.every((l): l is PlanLine => l !== null) ? lines : null;
}

/** What a reply asks for. Anything it can't read is "help". */
export function parseReply(raw: string, c: ReplyContext): Command {
  const text = raw.normalize("NFKC").replace(/[‘’]/g, "'").replace(/[“”]/g, '"').trim();
  // iMessage reactions can arrive as texts.
  if (/^(?:(?:loved|liked|disliked|laughed at|emphasized|questioned) "|removed an? .+ from "|reacted .+ to ")/i.test(text)) return { do: "ignore" };
  const cmd = command(text, c);
  if (c.asked !== "reason") return cmd;

  // The last text asked why. Anything that isn't clearly another command is the answer.
  if (text.endsWith("?")) return cmd;
  const pick = /^([1-3])[.)]?$/.exec(text);
  if (pick) return { do: "skip", reason: SKIP_REASONS[Number(pick[1]) - 1] };
  if (text && (cmd.do === "help" || (cmd.do === "plan" && !cmd.lines.some((l) => l.category)))) return { do: "skip", reason: text };
  return cmd;
}

/**
 * Whether a reply says more than the words above can carry: nothing matched, or it's a SKIP that goes on to name a day or
 * a second thing to do, which would otherwise be taken for its reason.
 */
export function unclear(c: Command): boolean {
  return c.do === "help" || (c.do === "plan" && !c.lines.some((l) => l.category)) ||
    (c.do === "skip" && /^(?:and|then|everything|all|week|today|tonight|tomorrow|this|next|(?:on )?(?:sun|mon|tue|wed|thu|fri|sat)[a-z]*day)\b/i.test(c.reason ?? ""));
}

function command(text: string, c: ReplyContext): Command {
  const line = text.replace(/[ \t]+/g, " ").replace(/[\s.!?]+$/, "");
  const s = tidy(line);
  const named = (rest: string | undefined) => (rest ? matchCategory(rest, c.categories) : undefined);

  const go = /^(?:go|start|begin)(?: (?:now|it))?(?: (.+))?$/.exec(s);
  if (go) {
    const category = named(go[1]);
    return go[1] && !category ? { do: "help" } : { do: "go", ...(category && { category }) };
  }

  const skip = /^skip\b[\s:,-]*(?:(?:it|this|this one)\b[\s:,-]*)?(?:(?:because|cuz|bc) )?([\s\S]*)$/i.exec(line);
  if (skip) {
    const rest = skip[1].trim();
    if (!rest) return { do: "skip" };
    const canned = (r: string) => (/^[1-3]$/.test(r) ? SKIP_REASONS[Number(r) - 1] : r);
    const lead = leadingCategory(rest, c.categories);
    if (!lead) return { do: "skip", reason: canned(rest) };
    const reason = canned(lead.rest.replace(/^[\s:,-]+/, "").replace(/^(?:because|cuz|bc) /i, ""));
    return { do: "skip", category: lead.category, ...(reason && { reason }), rest };
  }

  const done = /^(?:done|finish|finished)(?: (.+))?$/.exec(s);
  if (done) {
    const minutes = done[1] ? (/^\d{1,3}$/.test(done[1]) ? Number(done[1]) : duration(done[1])) : undefined;
    return minutes === null ? { do: "help" } : { do: "done", ...(minutes !== undefined && { minutes }) };
  }

  if (/^(?:resume|unpause)$/.test(s)) return { do: "resume" };
  const pause = /^pause(?: (?:for )?(?:(today)|(an?|\d{1,3}) ?(d|days?|w|wks?|weeks?)?))?$/.exec(s);
  if (pause) {
    const n = !pause[2] ? 1 : /^a/.test(pause[2]) ? 1 : Number(pause[2]);
    const days = n * (pause[3]?.[0] === "w" ? 7 : 1);
    return days >= 1 && days <= 366 ? { do: "pause", days } : { do: "help" };
  }

  if (/^same(?: as (?:yesterday|last time))?$/.test(s)) return { do: "same" };
  if (/^(?:today|schedule|list)$/.test(s) || (/\btoday\b/.test(s) && !/\b(?:and|tomorrow|yesterday|week|how)\b/.test(s) && /\b(?:what|whats|what's|show|list|schedule|scheduled)\b/.test(s))) return { do: "today" };

  const fix = /^(shorter|shorten|drop)(?: (?:it|(.+?)))??(?: (?:this|for the|the rest of the) week)?$/.exec(s);
  if (fix) {
    const category = named(fix[2]);
    return fix[2] && !category ? { do: "help" } : { do: fix[1] === "drop" ? "drop" : "shorter", ...(category && { category }) };
  }

  const later = /^(?:\+ ?|in )(\d.*)$/.exec(s);
  if (later) {
    const minutes = /^\d{1,3}$/.test(later[1]) ? Number(later[1]) : duration(later[1]);
    return minutes && minutes <= 720 ? { do: "later", minutes } : { do: "help" };
  }

  // "20" is minutes when a session just ended, and always from 13 up, where it can't be an hour.
  const minutes = duration(s) ?? (/^\d{1,3}$/.test(s) && (c.asked === "minutes" || Number(s) > 12) ? Number(s) : null);
  if (minutes !== null) return { do: "minutes", minutes };

  const at = parseWhen(s, c.now, c.hours);
  if (at) return { do: "move", at };

  const lead = leadingCategory(line, c.categories);
  const logged = lead && duration(tidy(lead.rest));
  if (lead && logged) return { do: "minutes", minutes: logged, category: lead.category };

  const lines = planLines(line, c);
  // One long unknown name is a sentence with a number in it, not a plan.
  if (lines && (lines.length > 1 || lines[0].category || lines[0].name.split(" ").length <= 3)) return { do: "plan", lines };
  return { do: "help" };
}
