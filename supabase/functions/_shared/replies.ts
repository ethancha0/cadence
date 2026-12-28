// Acts on a text reply and says what happened. lib/when.ts reads the words, and Claude the ones it can't (understand.ts); the functions in supabase/session-actions.sql
// check the rules and write. Runs with the service role, which bypasses row-level security, so every query here filters
// by the user the phone number belongs to. No npm: imports, so `node --test` can load it.
//
// They pass through a shared number, so a reply about a block names its category, not its label, unless it has no category.
// Tasks are named only in answers: about tasks, or what today has. Written like a friend texting: lowercase, no full stop at the end, plain characters.
import type { PlannedSession } from "../../../lib/types.ts";
import { type Command, dayBegins, type Hours, localDate, type Named, parseReply, sayClock, sayDate, sayRange, SKIP_REASONS, unclear } from "../../../lib/when.ts";
import { syncBlocks } from "./calendar-sync.ts";
import { clearColor, createEvent, type Creds, GCalError, updateEvent } from "./gcal.ts";
import { loadPlanning, startBlocks } from "./plan.ts";
import { blockFor } from "./task-match.ts";
import { type Ask, commandsFrom, type Facts, plainAnswer, promptFor, sinceMonday, SYSTEM } from "./understand.ts";

// The supabase-js client, typed loosely so this file needs no npm: import.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Db = { from(table: string): any; rpc(fn: string, args: Record<string, unknown>): any };

export interface Incoming {
  user_id: string;
  body: string;
  received_at: string;
}

export interface Answer {
  /** null: nothing to say back, e.g. to a reaction. */
  body: string | null;
  kind?: "reply" | "ask_reason";
  /** What the answer is about, so the next reply can be about it too. */
  planned?: string | null;
  session?: string | null;
}

interface Block {
  id: string;
  category: string | null;
  label: string;
  status: PlannedSession["status"];
  starts_at: string;
  ends_at: string;
  google_event_id: string | null;
}

const HELP = "you can say go, a time like 4pm or +30, skip and why, done, today, same, a plan like bass 8:30, or pause";
const NOT_READ = "hmm didn't get that one.";
const READS_A_DAY = 60; // texts in 24 hours, after which Claude isn't asked, so a bug or a lost phone can't run up a bill
const CONTEXT_MS = 12 * 36e5; // a reply is about a text from the past 12 hours

/** The database's sentences are shared with the app and the Claude connector, so they're only made casual here. */
const casual = (s: string) => (s.charAt(0).toLowerCase() + s.slice(1)).replace(/\.$/, "");

/** A refusal the user should read, as opposed to something breaking. */
class Refusal extends Error {}

/** Unwraps a query. The functions in session-actions.sql refuse with `raise exception`, whose text is for the user. */
async function must<T>(q: PromiseLike<{ data: unknown; error: { message: string; code?: string } | null }>): Promise<T> {
  const { data, error } = await q;
  if (error?.code === "P0001") throw new Refusal(error.message);
  if (error) throw new Error(error.message);
  return data as T;
}

/** `ask` reads what the parser can't; without it (no API key), those get the list of replies. */
export async function answer(db: Db, creds: Creds, m: Incoming, f: typeof fetch = fetch, ask: Ask | null = null): Promise<Answer> {
  const uid = m.user_id;
  const now = new Date(m.received_at);
  const own = (table: string, cols: string) => db.from(table).select(cols).eq("user_id", uid);

  // First, whatever was moved in Google Calendar since the last look.
  const calendar = await syncBlocks(db, creds, f, uid);
  const [picked] = calendar === "off" ? [] : await must<{ block_calendar: string | null }[]>(own("day_settings", "block_calendar"));
  const blockCalendar = picked?.block_calendar ?? null;

  const [settings, categories, texts] = await Promise.all([
    must<{ timezone: string; day_start: string; wind_down: string }[]>(own("day_settings", "timezone, day_start, wind_down")),
    must<Facts["categories"]>(own("categories", "id, name, weekly_goal_minutes").eq("archived", false).order("position", { ascending: true })),
    must<{ kind: string; body: string; planned_id: string | null; session_id: string | null }[]>(
      own("text_messages", "kind, body, planned_id, session_id").eq("direction", "out").in("status", ["sending", "sent"])
        .gt("created_at", new Date(now.getTime() - CONTEXT_MS).toISOString()).order("created_at", { ascending: false }).limit(30),
    ),
  ]);
  const hours: Hours = { timezone: settings[0].timezone, dayStart: settings[0].day_start, windDown: settings[0].wind_down };
  const tz = hours.timezone;

  const asked = texts[0]?.kind === "ask_reason" ? "reason" : texts[0]?.session_id ? "minutes" : undefined;
  const cmd = parseReply(m.body, { now, hours, categories, asked });
  const nameOf = (b: Pick<Block, "category" | "label">) => b.category ?? (b.label.trim().slice(0, 40) || "Session");
  const range = (b: Pick<Block, "starts_at" | "ends_at">) => sayRange(tz, new Date(b.starts_at), new Date(b.ends_at), now);
  const known = () => (categories.length ? `, you've got ${categories.map((c) => c.name).join(", ")}` : "");
  const overlapNote = (o: Block[]) => (o.length ? `. heads up, that overlaps ${o.map((b) => `${nameOf(b)} at ${sayClock(tz, new Date(b.starts_at))}`).join(" and ")}` : "");

  // ---------- which block ----------

  const COLS = "id, category_id, label, status, starts_at, ends_at, plan, google_event_id, session_id";
  type Row = PlannedSession & { google_event_id: string | null };
  const untimed = (b: Row) => b.status === "caught_up" && !b.session_id;
  const lastTexted = async (): Promise<Row | undefined> => {
    const id = texts.find((t) => t.planned_id)?.planned_id;
    return id ? byId(id) : undefined;
  };
  const byId = async (id: string): Promise<Row | undefined> => (await must<Row[]>(own("planned_sessions", COLS).eq("id", id)))[0];
  /**
   * The block a reply is about: the last one texted about, or for a named category its running or next block, else its
   * last one missed or skipped today. `open` only takes one that's still planned. `orDone` also takes one that only counts
   * as done because of its color.
   */
  const findBlock = async (category: Named | undefined, open: boolean, orDone = false): Promise<Row | undefined> => {
    const last = await lastTexted();
    if (!category && last && (!open || last.status === "planned")) return last;
    const fits = (b: Row) => b.status === "planned" || (!open && (b.status === "missed" || b.status === "skipped")) || (orDone && untimed(b));
    if (category && last?.category_id === category.id && fits(last)) return last;
    const near = (await must<Row[]>(
      own("planned_sessions", COLS).gt("ends_at", dayBegins(tz, now).toISOString()).lt("starts_at", dayBegins(tz, now, 7).toISOString())
        .order("starts_at", { ascending: true }),
    )).filter((b) => (!category || b.category_id === category.id) && fits(b));
    const ahead = near.find((b) => b.status === "planned" && Date.parse(b.ends_at) > now.getTime());
    // With nothing named, only the block that's on now can be meant. Else the last one, for the refusal that says why not.
    if (!category) return ahead && Date.parse(ahead.starts_at) <= now.getTime() ? ahead : last;
    return ahead ?? near.filter((b) => Date.parse(b.starts_at) <= now.getTime()).at(-1);
  };
  /** After a list of blocks, when it might be out of date. */
  const stale = calendar === "failed" ? "\n(couldn't check your google calendar just now, so this might be old)" : "";
  const none = (category: Named | undefined, example: string): Answer => ({
    body: category ? `don't see a ${category.name} block to change. say ${category.name.toLowerCase()} 4pm and i'll plan one` : `which block? say like ${example}, or today to see what you've got`,
  });

  type TaskRow = Facts["tasks"][number];
  const titleOf = (t: { title: string }) => t.title.replace(/\s+/g, " ").trim().slice(0, 80);
  const listed = (names: string[]) => (names.length < 3 ? names.join(" and ") : `${names.slice(0, -1).join(", ")} and ${names.at(-1)}`);
  /** Open tasks by due date, up to `day`. An archived category's don't show on the Tasks page either. */
  const tasksDue = async (day: string) =>
    (await must<TaskRow[]>(own("tasks", "id, category_id, title, due_date").is("done_at", null).lte("due_date", day).order("due_date", { ascending: true }).order("created_at", { ascending: true }).limit(1000)))
      .filter((t) => categories.some((c) => c.id === t.category_id));
  /**
   * Today's tasks for the "today" list, and a question about the ones with no time set aside. It comes last, as a text
   * that ends in a question is what sends the reply to Claude (below).
   */
  const tasksToday = async (blocks: Row[], redo: Row[], blockName: (b: Row) => string): Promise<string> => {
    const day = localDate(tz, now);
    const all = await tasksDue(day);
    const due = all.filter((t) => t.due_date === day);
    const late = all.length - due.length;
    const more = late ? `${late} past due` : "";
    const dayOf = (b: Row) => localDate(tz, new Date(b.starts_at));
    const again = listed(redo.map((b) => `${blockName(b)}${dayOf(b) === day ? "" : ` from ${sayDate(dayOf(b), day)}`}`));
    const redoing = redo.length ? `you marked ${again} to reschedule` : "";
    const redoQuestion = redoing && `${redoing}${ask ? `. when do you wanna do ${redo.length > 1 ? "them" : "it"}?` : ""}`;
    if (!due.length) return `no tasks due today${more && `, ${more}`}${redoing && `\n\n${redoQuestion}`}`;

    const where = due.map((task) => ({ task, match: blockFor(task, blocks) }));
    const slot = (b: Row) => `${sayClock(tz, new Date(b.starts_at))} ${blockName(b)}`;
    const MOST = 10;
    const lines = where.slice(0, MOST).map(({ task, match }) => `- ${titleOf(task)}${match?.sure ? ` (${slot(match.block)})` : ""}`);
    if (due.length > MOST) lines.push(`- and ${due.length - MOST} more`);
    const list = [`due today${more && ` (plus ${more})`}:`, ...lines].join("\n");

    const named = (tasks: TaskRow[]) => listed(tasks.length > 5 ? [...tasks.slice(0, 4).map(titleOf), `${tasks.length - 4} more`] : tasks.map(titleOf));
    const maybe = new Map<Row, TaskRow[]>();
    for (const { task, match } of where) if (match && !match.sure) maybe.set(match.block, [...(maybe.get(match.block) ?? []), task]);
    const none = where.filter((w) => !w.match).map((w) => w.task);
    const unplanned = none.length ? `${named(none)} ${none.length > 1 ? "aren't" : "isn't"} ${blockCalendar ? "on your calendar" : "planned"} yet` : "";
    if (!ask) return list + [unplanned, redoQuestion].filter(Boolean).map((s) => `\n\n${s}`).join(""); // the answer to a question needs Claude
    const questions = [...maybe].map(([b, tasks]) => `${tasks.length > 1 ? "are" : "is"} ${named(tasks)} what your ${slot(b)} is for?`);
    if (unplanned) questions.push(`${unplanned}. when do you wanna do ${none.length > 1 ? "them" : "it"}?`);
    if (redoing) questions.push(redoQuestion);
    return list + (questions.length ? `\n\n${questions.join(" ")}` : "");
  };

  /** Missed blocks of the past week whose color in Google Calendar says they need a new time. One that got it is a new block, or planned again. */
  const toRedo = async (): Promise<Row[]> => {
    const { data, error } = await own("planned_sessions", COLS).eq("status", "missed").not("redo_at", "is", null).not("google_event_id", "is", null)
      .gte("starts_at", dayBegins(tz, now, -7).toISOString()).order("starts_at", { ascending: true });
    if (error?.code === "42703") return []; // the SQL from before this existed
    if (error) throw new Error(error.message);
    return data;
  };

  // ---------- actions ----------

  /**
   * Makes Google Calendar match. Blocks planned in Cadence stay moved whatever Google says, and only the ones that have an
   * event need this. When blocks come from a calendar, that has the last word: what it didn't take is undone.
   */
  const syncGoogle = async (blocks: Block[]): Promise<string> => {
    const results = await Promise.allSettled(blocks.filter((b) => b.google_event_id || blockCalendar).map(async (b) => {
      const time = { start: b.starts_at, end: b.ends_at, timeZone: tz };
      try {
        if (b.google_event_id) return void (await updateEvent(db, creds, b.google_event_id, time, f, uid, blockCalendar ?? "primary"));
        const made = await createEvent(db, creds, { title: b.label || nameOf(b), ...time, source: `planned_session:${b.id}` }, f, uid, blockCalendar!);
        await must(db.from("planned_sessions").update({ google_event_id: made.id }).eq("id", b.id).eq("user_id", uid).select("id"));
      } catch (e) {
        if (blockCalendar) {
          const row = b.google_event_id ? db.from("planned_sessions").update({ calendar_hold: null }) : db.from("planned_sessions").delete();
          await row.eq("id", b.id).eq("user_id", uid).select("id"); // one with an event goes back at the next sync
        }
        throw e;
      }
    }));
    const failed = results.filter((r) => r.status === "rejected");
    for (const r of failed) if (!(r.reason instanceof GCalError)) console.error("Google Calendar write failed", r.reason);
    if (!failed.length) return "";
    if (!blockCalendar) return ". couldn't update your google calendar tho";
    return `. wait no, google calendar didn't save ${failed.length === blocks.length ? "that" : "all of that"}, so it's staying how it is there`;
  };

  const move = async (b: Pick<Row, "id">, at: Date, minutes?: number): Promise<Answer> => {
    const colored = (await toRedo()).some((x) => x.id === b.id);
    const r = await must<{ block: Block; new_block: boolean; overlaps: Block[] }>(
      db.rpc("cadence_move_session_as", { uid, p_id: b.id, p_starts: at.toISOString(), p_ends: minutes ? new Date(at.getTime() + minutes * 6e4).toISOString() : null }),
    );
    const google = await syncGoogle([r.block]);
    // It has its new time, so it's no longer one that didn't happen. If this fails it's planned all the same.
    if (colored && !google && r.block.google_event_id && blockCalendar) {
      await clearColor(db, creds, r.block.google_event_id, f, uid, blockCalendar).catch((e) => console.error("Couldn't clear an event's color", e instanceof GCalError ? e.code : e));
    }
    return { body: `${r.new_block ? "ok, planned" : "moved"} ${nameOf(r.block)} ${r.new_block ? "for" : "to"} ${range(r.block)}${overlapNote(r.overlaps)}${google}`, planned: r.block.id };
  };

  const run = async (c: Command): Promise<Answer> => {
    switch (c.do) {
      case "ignore":
        return { body: null };
      case "help":
        return { body: HELP };

      case "go": {
        const b = c.block ? await byId(c.block) : await findBlock(c.category, true);
        if (!b) return none(c.category, "go bass");
        const { open, ctx } = await loadPlanning(db, uid);
        const r = await must<{ block: Block; ends_at: string }>(
          db.rpc("cadence_start_session_as", { uid, p_id: b.id, p_blocks: startBlocks(b, open, ctx), p_source: "text" }),
        );
        return { body: `ok ${nameOf(r.block)} is on till ${sayClock(tz, new Date(r.ends_at))}. say done if you finish early`, planned: r.block.id };
      }

      case "move": {
        if (c.at === "past") return { body: "that time already passed today. send a later one, or like tomorrow 9am" };
        const b = c.block ? await byId(c.block) : await findBlock(c.category, false);
        return b ? move(b, c.at, c.minutes) : none(c.category, "bass 4pm");
      }

      case "later": {
        const b = await findBlock(undefined, false);
        if (!b) return none(undefined, "bass 4pm");
        // From its start, or from now if that has passed, to the nearest 5 minutes.
        const from = Math.max(now.getTime(), Date.parse(b.starts_at));
        return move(b, new Date(Math.round((from + c.minutes * 6e4) / 3e5) * 3e5));
      }

      case "skip": {
        let { category, reason } = c;
        let b = c.block ? await byId(c.block) : await findBlock(category, false, true);
        if (!b && category && c.rest) {
          // "skip work ran late", with no Work block: it was a reason all along.
          b = await findBlock(undefined, false);
          if (b) [category, reason] = [undefined, c.rest];
        }
        if (!b) return none(category, "skip bass");
        const name = categories.find((x) => x.id === b.category_id)?.name ?? (b.label.trim().slice(0, 40) || "it");
        if (!reason && b.status !== "started" && (b.status !== "caught_up" || untimed(b)) && b.status !== "skipped") {
          return { body: `why skip ${name}? ${SKIP_REASONS.map((r, i) => `${i + 1} ${r.toLowerCase()}`).join(", ")}, or just tell me`, kind: "ask_reason", planned: b.id };
        }
        // Already started or skipped: the function says so, whatever the reason.
        const r = await must<{ block: Block }>(db.rpc("cadence_skip_session_as", { uid, p_id: b.id, p_reason: reason ?? "-" }));
        return { body: `ok, skipped ${nameOf(r.block)} at ${sayClock(tz, new Date(r.block.starts_at))}. send me a time if you wanna do it later`, planned: r.block.id };
      }

      case "done": {
        const [running] = await must<{ id: string }[]>(own("sessions", "id").is("ended_at", null).order("started_at", { ascending: false }).limit(1));
        if (!running) return { body: "nothing's running right now" };
        const r = await must<{ session_id: string; minutes: number; category: string | null; note?: string }>(
          db.rpc("cadence_finish_session_as", { uid, p_session: null, p_minutes: c.minutes ?? null }),
        );
        return { body: `ok, ${r.category ?? "session"} done, ${r.minutes} min${r.note ? `. ${casual(r.note)}` : ""}${c.minutes === undefined ? ". if it was less just text me the minutes" : ""}`, session: r.session_id };
      }

      case "minutes": {
        // Never the running session: this only corrects one that ended.
        const ended = await must<{ id: string }[]>(
          own("sessions", "id").gt("ended_at", dayBegins(tz, now).toISOString()).order("ended_at", { ascending: false }).limit(20),
        );
        const texted = texts.find((t) => t.session_id && ended.some((s) => s.id === t.session_id))?.session_id;
        let target: string | null | undefined = texted ?? ended[0]?.id;
        if (c.block) {
          const [b] = await must<{ session_id: string | null }[]>(own("planned_sessions", "session_id").eq("id", c.block));
          target = ended.find((s) => s.id === b?.session_id)?.id;
        } else if (c.category && ended.length) {
          const blocks = await must<{ session_id: string }[]>(own("session_blocks", "session_id").eq("category_id", c.category.id).in("session_id", ended.map((s) => s.id)));
          target = ended.find((s) => blocks.some((b) => b.session_id === s.id))?.id;
        }
        if (!target) return { body: `no ${c.category ? `${c.category.name} ` : ""}session ended today. if one's still running say done` };
        const r = await must<{ minutes: number; category: string | null }>(db.rpc("cadence_finish_session_as", { uid, p_session: target, p_minutes: c.minutes }));
        return { body: `got it, ${r.category ?? "that session"} is ${r.minutes} min`, session: target };
      }

      case "today": {
        const blocks = await must<Row[]>(
          own("planned_sessions", COLS).gte("starts_at", dayBegins(tz, now).toISOString()).lt("starts_at", dayBegins(tz, now, 1).toISOString())
            .order("starts_at", { ascending: true }),
        );
        const running = await must<{ id: string }[]>(own("sessions", "id").is("ended_at", null));
        const redo = await toRedo();
        const status = (b: Row) =>
          redo.some((x) => x.id === b.id) ? "needs a new time" :
          b.status === "started" ? (running.some((s) => s.id === b.session_id) ? "running" : "done")
          : b.status === "caught_up" ? "done"
          : b.status === "planned" && Date.parse(b.starts_at) <= now.getTime() ? "now, not started" : b.status;
        const all = new Map((await must<Named[]>(own("categories", "id, name"))).map((x) => [x.id, x.name]));
        const blockName = (b: Row) => nameOf({ category: all.get(b.category_id ?? "") ?? null, label: b.label });
        const schedule = blocks.length ? ["here's today:", ...blocks.map((b) => `${range(b)} ${blockName(b)}: ${status(b)}`)].join("\n")
          : `nothing ${blockCalendar ? "on your calendar" : "planned"} today. say same to copy your last planned day, or something like bass 4pm`;
        return { body: `${schedule}${stale}\n\n${await tasksToday(blocks, redo, blockName)}` };
      }

      case "same": {
        const r = await must<{ added: Block[]; past: { category: string; starts_at: string }[] }>(db.rpc("cadence_copy_day_as", { uid }));
        const google = await syncGoogle(r.added.filter((b) => !b.google_event_id)); // the ones that were there already have one
        const gone = r.past.map((p) => `${p.category} ${sayClock(tz, new Date(p.starts_at))}`).join(", ");
        const added = r.added.map((b) => `${nameOf(b)} ${range(b)}`).join(", ");
        return { body: `${added ? `you're set for today: ${added}` : "those times already passed today. try something like bass 4pm"}${gone && added ? `. left out ${gone}, already passed` : ""}${google}` };
      }

      case "plan": {
        const [only] = c.lines;
        // One category and a time moves its block if it has one. A list always adds.
        if (!c.add && c.lines.length === 1 && only.category && only.at !== "past") {
          const b = await findBlock(only.category, false);
          if (b) return move(b, only.at);
        }
        const [added, clashes, notes]: [Block[], Block[], string[]] = [[], [], []];
        for (const l of c.lines) {
          if (!l.category) notes.push(`you don't have a category called ${l.name}${known()}`);
          else if (l.at === "past") notes.push(`that time for ${l.category.name} already passed today`);
          else {
            const r = await must<{ block: Block; overlaps: Block[] }>(db.rpc("cadence_add_session_as", { uid, p_category: l.category.id, p_starts: l.at.toISOString() }));
            const sized = c.minutes && Date.parse(r.block.ends_at) - Date.parse(r.block.starts_at) !== c.minutes * 6e4
              ? await must<{ block: Block; overlaps: Block[] }>(db.rpc("cadence_move_session_as", {
                uid, p_id: r.block.id, p_starts: l.at.toISOString(), p_ends: new Date(l.at.getTime() + c.minutes * 6e4).toISOString(),
              }))
              : r;
            added.push(sized.block);
            clashes.push(...sized.overlaps);
          }
        }
        const google = await syncGoogle(added);
        const said = added.length ? [`ok, planned ${added.map((b) => `${nameOf(b)} ${range(b)}`).join(", ")}${overlapNote([...new Map(clashes.map((b) => [b.id, b])).values()])}${google}`] : [];
        return { body: [...said, ...notes].join(". "), planned: added.length === 1 ? added[0].id : null };
      }

      case "shorter":
      case "drop": {
        const last = await lastTexted();
        const category = c.category ?? categories.find((x) => x.id === last?.category_id);
        if (!category) return { body: `which one? say like ${c.do} bass` };
        if (c.do === "drop") {
          const { dropped } = await must<{ dropped: number }>(db.rpc("cadence_drop_as", { uid, p_category: category.id }));
          return { body: dropped ? `ok, dropped ${category.name} for the rest of the week, ${dropped} block${dropped === 1 ? "" : "s"} skipped` : `no more ${category.name} blocks this week` };
        }
        const r = await must<{ added: boolean; blocks: Block[] }>(
          db.rpc("cadence_shorten_as", { uid, p_category: category.id, p_block: last?.category_id === category.id ? last.id : null }),
        );
        const google = await syncGoogle(r.blocks);
        const list = r.blocks.map(range).join(", ");
        return { body: `${r.added ? `ok, planned a shorter ${category.name}` : `ok, made ${category.name} shorter`}: ${list}${google}`, planned: r.blocks[0].id };
      }

      case "tasks": {
        const at = new Date().toISOString();
        const change = c.done ? { done_at: at, updated_at: at } : c.day ? { due_date: c.day, updated_at: at } : null;
        // Only what's still open: one could have been ticked off in the app a moment ago.
        const ids = c.tasks.map((t) => t.id);
        const rows = await must<{ id: string }[]>(
          change ? db.from("tasks").update(change).eq("user_id", uid).in("id", ids).is("done_at", null).select("id") : own("tasks", "id").in("id", ids).is("done_at", null),
        );
        const tasks = c.tasks.filter((t) => rows.some((r) => r.id === t.id));
        if (!tasks.length) return { body: "looks like that's already done" };
        const names = (list: typeof tasks) => list.map((t) => t.title.replace(/\s+/g, " ").trim().slice(0, 80)).join(", ");
        // One note per category, where the next session there brings it back up.
        let kept = true;
        for (const id of c.reason ? new Set(tasks.map((t) => t.category_id)) : []) {
          const mine = tasks.filter((t) => t.category_id === id);
          const { error } = await db.from("notes").insert({
            user_id: uid, category_id: id, task_id: mine.length === 1 ? mine[0].id : null, task_title: names(mine).slice(0, 300), delta: c.reason, source: "claude",
          });
          // The tasks have already changed, so say so rather than fail.
          if (error) {
            kept = false;
            console.error("Couldn't save a note", error.code);
          }
        }
        const noted = c.reason ? (kept ? ". noted why too" : ". couldn't save why tho") : "";
        const many = tasks.length > 1;
        if (c.done) return { body: `nice, checked off ${names(tasks)}${noted}` };
        if (c.day) return { body: `ok, moved ${many ? `${tasks.length} things` : names(tasks)} to ${sayDate(c.day, localDate(tz, now))}${many ? `: ${names(tasks)}` : ""}${noted}` };
        return { body: `${kept ? "got it, wrote that down" : "got it, but i couldn't save that"}. want me to move ${many ? `those ${tasks.length}` : names(tasks)} to another day?` };
      }

      case "timeblock": {
        // Only what's still open: one could have been ticked off in the app a moment ago.
        const still = await must<{ id: string }[]>(own("tasks", "id").in("id", c.tasks.map((t) => t.id)).is("done_at", null));
        const tasks = c.tasks.filter((t) => still.some((r) => r.id === t.id));
        if (!tasks.length) return { body: "looks like that's already done" };
        const names = listed(tasks.map(titleOf));
        // 0 minutes: split when the block starts, as for a block moved to a new day.
        const items = tasks.map((t) => ({ task_id: t.id, task_title: t.title, category_id: t.category_id, minutes: 0, suggested: 0 }));
        const save = (b: Row, extra: { label?: string } = {}) => {
          const plan = [...b.plan, ...items.filter((i) => !b.plan.some((x) => x.task_id === i.task_id))];
          return must(db.from("planned_sessions").update({ ...extra, plan }).eq("id", b.id).eq("user_id", uid).select("id"));
        };
        if ("block" in c) {
          const b = await byId(c.block);
          if (!b || b.status === "missed" || b.status === "skipped") return { body: `that block didn't happen, so send me a new time for ${names}` };
          if (b.status === "planned") await save(b); // once it has started, its tasks are set
          const category = categories.find((x) => x.id === b.category_id)?.name ?? null;
          return { body: `got it, ${names} ${tasks.length > 1 ? "go" : "goes"} with ${nameOf({ category, label: b.label })} at ${sayClock(tz, new Date(b.starts_at))}`, planned: b.id };
        }
        let r = await must<{ block: Block; overlaps: Block[] }>(db.rpc("cadence_add_session_as", { uid, p_category: tasks[0].category_id, p_starts: c.at.toISOString() }));
        const made = (await byId(r.block.id))!;
        const fresh = !made.google_event_id && !made.label && !made.plan.length; // else that category already had a block right then
        const label = tasks.map(titleOf).join(", ").slice(0, 200);
        await save(made, fresh ? { label } : {});
        if (c.minutes && Date.parse(r.block.ends_at) - Date.parse(r.block.starts_at) !== c.minutes * 6e4) {
          r = await must(db.rpc("cadence_move_session_as", { uid, p_id: made.id, p_starts: c.at.toISOString(), p_ends: new Date(c.at.getTime() + c.minutes * 6e4).toISOString() }));
        }
        const google = await syncGoogle([{ ...r.block, label: fresh ? label : made.label }]);
        return { body: `ok, blocked ${range(r.block)} for ${names}${overlapNote(r.overlaps)}${google}`, planned: r.block.id };
      }

      case "pause": {
        const back = dayBegins(tz, now, c.days);
        await must(db.from("day_settings").update({ texts_paused_until: localDate(tz, now, c.days) }).eq("user_id", uid).select("user_id"));
        const day = new Intl.DateTimeFormat("en-US", { timeZone: tz, weekday: "short", month: "short", day: "numeric" }).format(back).replace(/,/g, "");
        return { body: `ok, i'll leave you alone till ${c.days === 1 ? "tomorrow" : day}. say resume if you want me back sooner` };
      }
      case "resume":
        await must(db.from("day_settings").update({ texts_paused_until: null }).eq("user_id", uid).select("user_id"));
        return { body: "i'm back, texts are on again" };
    }
  };

  const attempt = async (c: Command): Promise<Answer> => {
    try {
      return await run(c);
    } catch (e) {
      if (!(e instanceof Refusal)) throw e;
      // What to reply next, where the refusal doesn't say.
      const body = e.message.replace(/Finish it first\.$/, "say done to finish it first").replace(/Move it to a new time( first| instead)?\.$/, "send me a new time, like 4pm")
        .replace(/^That session has no category.*/, "i can't tell which category that one is. put the category's name in its title, then say go again");
      return { body: casual(body), planned: texts.find((t) => t.planned_id)?.planned_id ?? null };
    }
  };

  // ---------- what the parser couldn't read ----------

  const facts = async (): Promise<Facts> => {
    const [blocks, logged, running, tasks, recent, redo] = await Promise.all([
      must<Facts["blocks"]>(
        own("planned_sessions", "id, category_id, label, status, starts_at, ends_at, session_id, plan").gte("starts_at", dayBegins(tz, now, -7).toISOString())
          .lt("starts_at", dayBegins(tz, now, 8).toISOString()).order("starts_at", { ascending: true }).limit(150),
      ),
      must<Facts["logged"]>(
        own("session_blocks", "session_id, category_id, started_at, spent_seconds").gte("started_at", dayBegins(tz, now, -7 - sinceMonday(tz, now)).toISOString())
          .order("started_at", { ascending: true }).limit(500),
      ),
      must<{ id: string }[]>(own("sessions", "id").is("ended_at", null).order("started_at", { ascending: false }).limit(1)),
      must<Facts["tasks"]>(own("tasks", "id, category_id, title, due_date").is("done_at", null).order("due_date", { ascending: true, nullsFirst: false }).limit(1000)),
      must<Facts["texts"]>(
        own("text_messages", "direction, body").in("status", ["sending", "sent", "processed"]).gt("created_at", new Date(now.getTime() - CONTEXT_MS).toISOString())
          .order("created_at", { ascending: false }).limit(8),
      ),
      toRedo(),
    ]);
    return { now, hours, calendar, categories, blocks: blocks.map((b) => ({ ...b, redo: redo.some((x) => x.id === b.id) })), logged, running: running[0] ?? null,
      // An archived category's tasks don't show on the Tasks page either.
      tasks: tasks.filter((t) => categories.some((c) => c.id === t.category_id)), texts: recent.reverse(), about: texts.find((t) => t.planned_id)?.planned_id ?? null };
  };

  const readByClaude = async (reader: Ask): Promise<Answer> => {
    const today = await must<unknown[]>(own("text_messages", "id").eq("direction", "in").gt("created_at", new Date(now.getTime() - 864e5).toISOString()).limit(READS_A_DAY + 1));
    if (today.length > READS_A_DAY) return { body: HELP };
    const known = await facts();
    const reading = await reader(SYSTEM, promptFor(m.body, known));
    const commands = reading && commandsFrom(reading.actions, m.body, known);
    if (!commands) return { body: `${NOT_READ} ${HELP}` };
    if (!commands.length) return { body: plainAnswer(reading.answer) ?? `${NOT_READ} ${HELP}`, planned: known.about };

    const said: Answer[] = [];
    for (const c of commands) {
      said.push(await attempt(c));
      if (said.at(-1)?.kind === "ask_reason") break; // the next text answers that question
    }
    const last = said.at(-1)!;
    return { ...last, body: said.map((a) => a.body).filter(Boolean).join("\n") };
  };

  // After the check-in, "done" is about the tasks it listed, unless a session is still running.
  const aboutTasks = cmd.do === "done" && texts[0]?.kind === "recap" && !(await must<unknown[]>(own("sessions", "id").is("ended_at", null).limit(1))).length;
  // "what do i have left today" and "what did i do today" ask for more than the list.
  const aboutToday = cmd.do === "today" && /\b(?:left|remaining|still|next|did|done|finished|missed)\b/i.test(m.body);
  // Cadence just asked something, so a time or a number answers that. Without this, "4pm" would move the last block.
  const answers = texts[0]?.kind === "reply" && texts[0].body.trimEnd().endsWith("?") && ["move", "later", "minutes", "plan"].includes(cmd.do);
  if (ask && (unclear(cmd) || aboutTasks || aboutToday || answers) && !/^\s*(?:help|\?)?\s*$/i.test(m.body)) return readByClaude(ask);
  return attempt(cmd);
}
