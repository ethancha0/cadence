import assert from "node:assert/strict";
import { test } from "node:test";
import { type AgendaBlock, buildAgenda } from "./agenda.ts";
import type { CalEvent } from "./types.ts";

const from = new Date("2026-12-23T22:00:00Z");
const to = new Date("2026-12-24T22:00:00Z");
const event = (id: string, start: string, end: string, more: Partial<CalEvent> = {}): CalEvent => ({
  id: `feed:${id}`, calendar: "feed", title: id, start, end, allDay: false, ...more,
});
const block = (id: string, starts_at: string, ends_at: string, more: Partial<AgendaBlock> = {}): AgendaBlock => ({
  id, category_id: "c1", starts_at, ends_at, label: "", status: "planned", google_event_id: null, ...more,
});
const build = (events: CalEvent[], blocks: AgendaBlock[] = [], calendars = [{ id: "feed", ok: true }] as { id: string; ok: boolean; error?: string }[]) =>
  buildAgenda({ events, blocks, calendars, categoryName: (id) => (id === "c1" ? "LeetCode" : undefined), from, to });
const titles = (a: ReturnType<typeof build>) => a.items.map((i) => i.title);

test("events and blocks come back as one list, in start order", () => {
  const a = build(
    [event("Dinner", "2026-12-24T03:00:00.000Z", "2026-12-24T04:00:00.000Z")],
    [block("b1", "2026-12-23T23:00:00+00:00", "2026-12-23T23:30:00+00:00")],
  );
  assert.deepEqual(titles(a), ["LeetCode", "Dinner"]);
  assert.deepEqual(a.items[0], { id: "b1", title: "LeetCode", starts_at: "2026-12-23T23:00:00.000Z", ends_at: "2026-12-23T23:30:00.000Z" });
  assert.equal(a.calendar_error, null);
});

test("a block's label wins over its category, and neither still has a name", () => {
  const at = ["2026-12-23T23:00:00Z", "2026-12-23T23:30:00Z"] as const;
  assert.deepEqual(titles(build([], [block("b", ...at, { label: "Mock interview" })])), ["Mock interview"]);
  assert.deepEqual(titles(build([], [block("b", ...at, { category_id: null })])), ["Time block"]);
});

test("Google's copy of a block shows once, and a skipped block hides both", () => {
  const e = event("gid1", "2026-12-23T23:00:00.000Z", "2026-12-23T23:30:00.000Z");
  const mine = (status: AgendaBlock["status"]) => block("b1", e.start, e.end, { google_event_id: "gid1", status });
  assert.deepEqual(titles(build([e], [mine("planned")])), ["LeetCode"]);
  assert.deepEqual(titles(build([e], [mine("skipped")])), []);
});

test("a block's status doesn't matter otherwise", () => {
  const rows = (["planned", "started", "caught_up", "missed"] as const).map((status) =>
    block(status, "2026-12-23T21:30:00Z", "2026-12-23T22:30:00Z", { status, label: status }),
  );
  assert.equal(build([], rows).items.length, 4);
});

test("all-day events are left out", () => {
  assert.deepEqual(titles(build([event("Holiday", "2026-12-23", "2026-12-25", { allDay: true })])), []);
});

test("only what's on now or starts within the window", () => {
  const a = build([
    event("over", "2026-12-23T21:00:00.000Z", "2026-12-23T22:00:00.000Z"),
    event("now", "2026-12-23T21:00:00.000Z", "2026-12-23T22:00:01.000Z"),
    event("past midnight", "2026-12-24T07:30:00.000Z", "2026-12-24T09:00:00.000Z"),
    event("too late", "2026-12-24T22:00:00.000Z", "2026-12-24T23:00:00.000Z"),
  ]);
  assert.deepEqual(titles(a), ["now", "past midnight"]);
});

test("when a calendar fails, the rest still comes back with the reason", () => {
  const a = build(
    [event("Class", "2026-12-23T23:00:00.000Z", "2026-12-24T00:00:00.000Z")],
    [],
    [{ id: "feed", ok: true }, { id: "other", ok: false, error: "Google timed out" }],
  );
  assert.deepEqual(titles(a), ["Class"]);
  assert.equal(a.calendar_error, "Google timed out");
});
