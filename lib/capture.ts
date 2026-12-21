// Quick capture: plain text or a voice memo → suggested tasks and calendar events, confirmed one by one on the Tasks page.
// Shared by the client (components/Capture.tsx) and the server route (app/api/capture/route.ts).
import type { Priority } from "./types";

/** What Claude suggests. Nothing is saved until the user confirms it. */
export type Suggestion =
  | { kind: "task"; title: string; category_id: string | null; priority: Priority; due_date: string | null }
  | {
      kind: "event";
      title: string;
      /** Local wall-clock times in the user's timezone: "YYYY-MM-DDTHH:MM", or "YYYY-MM-DD" when all_day. */
      start: string;
      end: string;
      all_day: boolean;
      location: string | null;
    };

export interface CaptureRequest {
  text: string;
  /** The browser's local date and time, so "this Thursday" and "tonight" resolve where the user is. */
  now: string; // "YYYY-MM-DDTHH:MM"
  tz: string;
  categories: { id: string; name: string }[];
  source: "text" | "voice";
}

export type CaptureResponse = { suggestions: Suggestion[] } | { error: string; code?: "not-set-up" };

/** Recordings older than this are deleted (components/Capture.tsx cleans up when the Tasks page opens). */
export const MEMO_DAYS = 7;
export const MAX_TEXT = 4000;

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const LOCAL = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/;
export const isDay = (s: unknown): s is string => typeof s === "string" && DAY.test(s) && !Number.isNaN(Date.parse(`${s}T00:00:00Z`));
export const isLocal = (s: unknown): s is string => typeof s === "string" && LOCAL.test(s) && !Number.isNaN(Date.parse(`${s}:00Z`));

/** "YYYY-MM-DDTHH:MM" for a Date, in the browser's timezone. */
export function localStamp(d = new Date()): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
}

/** The day after a "YYYY-MM-DD" (Google's all-day events end on the next day, exclusive). */
export function nextDay(d: string): string {
  const t = new Date(`${d}T00:00:00Z`);
  t.setUTCDate(t.getUTCDate() + 1);
  return t.toISOString().slice(0, 10);
}

/** "Thu Dec 24, 7:00 PM – 8:00 PM" / "Thu Dec 24 (all day)", for a suggestion card. */
export function whenLabel(s: Extract<Suggestion, { kind: "event" }>): string {
  const day = (v: string) => new Date(`${v.slice(0, 10)}T12:00:00`).toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" });
  if (s.all_day) return `${day(s.start)} (all day)`;
  const time = (v: string) => new Date(v).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  return s.start.slice(0, 10) === s.end.slice(0, 10) ? `${day(s.start)}, ${time(s.start)} – ${time(s.end)}` : `${day(s.start)}, ${time(s.start)} – ${day(s.end)}, ${time(s.end)}`;
}
