// What GET /api/agenda sends the Mac app: the calendar events and Week blocks that are on now or coming up, as one
// list. Pure, so it can be tested without a server.
import type { CalEvent, CalendarResponse, PlannedSession } from "./types.ts";

/** How far ahead the Mac app can see. */
export const AGENDA_HOURS = 24;

export interface AgendaItem {
  id: string;
  title: string;
  starts_at: string; // ISO instant
  ends_at: string;
}

export interface Agenda {
  /** In start order. Anything already over is left out. */
  items: AgendaItem[];
  /** Set when a calendar couldn't be read, so the app doesn't call missing events free time. */
  calendar_error: string | null;
}

export type AgendaBlock = Pick<PlannedSession, "id" | "category_id" | "starts_at" | "ends_at" | "label" | "status" | "google_event_id">;

/** Everything that overlaps [from, to), except all-day events and skipped blocks. */
export function buildAgenda(input: {
  events: CalEvent[];
  calendars: CalendarResponse["calendars"];
  blocks: AgendaBlock[];
  categoryName: (id: string) => string | undefined;
  from: Date;
  to: Date;
}): Agenda {
  // Google's copies of blocks made through the Claude connector, as on the Week page. A skipped block hides its copy too.
  const mirrored = new Set(input.blocks.flatMap((b) => (b.google_event_id ? [b.google_event_id] : [])));

  const events = input.events
    .filter((e) => !e.allDay && !mirrored.has(e.id.slice(e.id.lastIndexOf(":") + 1))) // ids are "<feed>:<Google event id>"
    .map((e) => ({ id: e.id, title: e.title, starts_at: e.start, ends_at: e.end }));
  const blocks = input.blocks
    .filter((b) => b.status !== "skipped")
    .map((b) => ({
      id: b.id,
      title: b.label || (b.category_id && input.categoryName(b.category_id)) || "Time block",
      starts_at: new Date(b.starts_at).toISOString(),
      ends_at: new Date(b.ends_at).toISOString(),
    }));

  const items = [...events, ...blocks]
    .filter((i) => Date.parse(i.ends_at) > input.from.getTime() && Date.parse(i.starts_at) < input.to.getTime())
    .sort((a, b) => a.starts_at.localeCompare(b.starts_at) || a.ends_at.localeCompare(b.ends_at));
  const failed = input.calendars.find((c) => !c.ok);
  return { items, calendar_error: failed ? failed.error ?? "Couldn't read a calendar" : null };
}
