import assert from "node:assert/strict";
import { test } from "node:test";
import { type Action, commandsFrom, type Facts, plainAnswer, promptFor, sinceMonday } from "./understand.ts";

const at = (s: string) => new Date(`${s}:00-08:00`).toISOString();
const block = (id: string, category_id: string, from: string, to: string, status: Facts["blocks"][number]["status"], session_id: string | null = null) =>
  ({ id, category_id, label: "", starts_at: at(from), ends_at: at(to), status, session_id });
const facts: Facts = {
  now: new Date(at("2026-12-29T18:05")), // a Tuesday
  hours: { timezone: "America/Los_Angeles", dayStart: "08:00:00", windDown: "23:00:00" },
  categories: [{ id: "b", name: "Bass", weekly_goal_minutes: 300 }, { id: "l", name: "LeetCode" }],
  calendar: "off",
  blocks: [
    block("p1", "b", "2026-12-27T08:30", "2026-12-27T09:30", "started", "s0"),
    block("p2", "b", "2026-12-29T08:30", "2026-12-29T09:30", "missed"),
    block("p3", "l", "2026-12-29T18:00", "2026-12-29T18:30", "planned"),
    block("p4", "b", "2026-12-30T16:00", "2026-12-30T17:00", "planned"),
  ],
  logged: [{ session_id: "s0", category_id: "b", started_at: at("2026-12-27T08:30"), spent_seconds: 3000 }, { session_id: "s1", category_id: "l", started_at: at("2026-12-28T10:00"), spent_seconds: 1500 }],
  running: null,
  tasks: [{ id: "k1", category_id: "l", title: "Two\n  Sum", due_date: "2026-12-28" }, { id: "k2", category_id: "l", title: "Trees", due_date: "2026-12-29" }, { id: "k3", category_id: "b", title: "Buy strings", due_date: "2027-01-05" }, { id: "k4", category_id: "b", title: "Learn a solo", due_date: "2027-01-06" }, { id: "k5", category_id: "b", title: "Fix the amp", due_date: null }],
  texts: [{ direction: "out", body: "LeetCode now, until 6:30." }],
  about: "p3",
};
const act = (a: Partial<Action>): Action => ({ action: "today", block: null, category: null, at: null, minutes: null, days: null, reason: null, tasks: null, day: null, ...a });
const one = (a: Partial<Action>, text = "") => commandsFrom([act(a)], text, facts)?.[0] ?? null;

test("the prompt has the clock, the schedule and the minutes", () => {
  const p = promptFor("what's left this week?", facts);
  for (const s of [
    "Now: Tuesday 2026-12-29 18:05 (America/Los_Angeles)", "Bass (goal 300 min a week), LeetCode", "b1 Sunday 2026-12-27 08:30-09:30 Bass: done, 50 min",
    "b2 Tuesday 2026-12-29 08:30-09:30 Bass: missed", "b3 Tuesday 2026-12-29 18:00-18:30 LeetCode: due now, not started", "b4 Wednesday 2026-12-30 16:00-17:00 Bass: planned",
    "last texted about b3", "this week, from Monday 2026-12-28: LeetCode 25", "last week: Bass 50", "Cadence: LeetCode now, until 6:30.", "<text>\nwhat's left this week?\n</text>",
  ]) assert.ok(p.includes(s), `${s}\n---\n${p}`);
  assert.match(promptFor("hi", { ...facts, blocks: [], logged: [], texts: [], about: null, running: { id: "s" } }), /A session is running\./);
});

test("tasks are counts by due date, on the user's day", () => {
  const p = promptFor("how many past due tasks do i have", facts);
  assert.ok(p.includes("Tasks, all categories: 5 open: 1 past due, 1 due today, 1 due in the 7 days after, 1 due later, 1 with no due date\nBass: 3 open: 0 past due, 0 due today, 1 due in the 7 days after, 1 due later, 1 with no due date\nLeetCode: 2 open: 1 past due, 1 due today,"), p);
  assert.ok(promptFor("hi", { ...facts, now: new Date(at("2026-12-28T23:59")) }).includes("5 open: 0 past due, 1 due today"));
  assert.ok(promptFor("hi", { ...facts, tasks: [] }).includes("Tasks, all categories: 0 open"));
});

test("open tasks are named, one to a line", () => {
  const p = promptFor("what's past due", facts);
  for (const s of ["\nt1 Two Sum (LeetCode, past due, was due Monday 2026-12-28)\n", "\nt2 Trees (LeetCode, due Tuesday 2026-12-29, maybe in b3)\n", "\nt5 Fix the amp (Bass, no due date)\n"]) assert.ok(p.includes(s), p);
  const many = promptFor("hi", { ...facts, tasks: Array.from({ length: 130 }, (_, i) => ({ id: `k${i}`, category_id: "b", title: "x".repeat(500), due_date: null })) });
  assert.equal(many.match(/^t\d+ x{120} \(/gm)?.length, 100);
  assert.ok(many.includes("\nand 30 more\n") && many.includes("130 open"));
  assert.ok(!promptFor("hi", { ...facts, tasks: [] }).includes("Open tasks:"));
});

test("a task due today says whether it has a time", () => {
  const p = promptFor("what's left today", { ...facts, blocks: facts.blocks.filter((b) => b.id !== "p3") });
  assert.ok(p.includes("t2 Trees (LeetCode, due Tuesday 2026-12-29, no time set aside)"), p);
});

test("a block marked to be rescheduled says so", () => {
  const p = promptFor("what do i need to redo", { ...facts, blocks: facts.blocks.map((b) => ({ ...b, redo: b.id === "p2" })) });
  assert.ok(p.includes("Bass: missed, and they marked it to be rescheduled\n"), p);
});

test("tasks can be given a new block or one that's there", () => {
  const tasks = [{ id: "k2", title: "Trees", category_id: "l" }];
  assert.deepEqual(one({ action: "task_plan", tasks: ["t2"], at: "2026-12-29T20:00", minutes: 45 }), { do: "timeblock", tasks, at: new Date(at("2026-12-29T20:00")), minutes: 45 });
  assert.deepEqual(one({ action: "task_link", tasks: ["t2"], block: "b3" }), { do: "timeblock", tasks, block: "p3" });
  for (const bad of [{ action: "task_plan", tasks: ["t2"] }, { action: "task_plan", at: "2026-12-29T20:00" }, { action: "task_plan", tasks: ["t99"], at: "2026-12-29T20:00" }, { action: "task_link", tasks: ["t2"] }, { action: "task_link", block: "b3" }] as Partial<Action>[]) {
    assert.equal(one(bad), null, JSON.stringify(bad));
  }
});

test("sinceMonday goes by the user's day", () => {
  assert.equal(sinceMonday("America/Los_Angeles", facts.now), 1);
  assert.equal(sinceMonday("America/Los_Angeles", new Date(at("2026-12-27T23:30"))), 6);
});

test("actions become the same commands a short reply gives", () => {
  assert.deepEqual(one({ action: "go", block: "b3" }), { do: "go", block: "p3" });
  assert.deepEqual(one({ action: "move", block: "b4", at: "2026-12-31T15:00" }), { do: "move", at: new Date(at("2026-12-31T15:00")), block: "p4" });
  assert.deepEqual(one({ action: "plan", category: "leetcode", at: "2026-12-30T15:00", minutes: 45 }), {
    do: "plan", lines: [{ name: "LeetCode", category: { id: "l", name: "LeetCode" }, at: new Date(at("2026-12-30T15:00")) }], add: true, minutes: 45,
  });
  assert.deepEqual(one({ action: "drop", block: "b2" }), { do: "drop", category: { id: "b", name: "Bass" } });
  assert.deepEqual(one({ action: "minutes", block: "b1", minutes: 20 }), { do: "minutes", minutes: 20, block: "p1" });
  assert.deepEqual(one({ action: "pause", days: 3 }), { do: "pause", days: 3 });
  assert.deepEqual(one({ action: "done" }), { do: "done" });
});

test("a skip reason has to be the person's own words", () => {
  assert.deepEqual(one({ action: "skip", block: "b4", reason: "sore hand" }, "skip tomorrow's bass, my hand is sore... Sore hand!"), { do: "skip", block: "p4", reason: "sore hand" });
  assert.deepEqual(one({ action: "skip", block: "b4", reason: "Too tired" }, "skip tomorrow's bass"), { do: "skip", block: "p4" });
});

test("anything that doesn't hold up is refused whole", () => {
  for (const a of [
    { action: "go", block: "b9" }, { action: "go", block: "p3" }, { action: "go", block: "b0" }, { action: "move", block: "b4" }, { action: "move", block: "b4", at: "5pm" },
    { action: "plan", category: "Guitar", at: "2026-12-30T15:00" }, { action: "plan", at: "2026-12-30T15:00" }, { action: "drop" }, { action: "minutes" },
    { action: "pause", days: 0 }, { action: "done", minutes: -5 }, { action: "done", minutes: 1.5 },
  ] as Partial<Action>[]) assert.equal(one(a), null, JSON.stringify(a));
  assert.equal(commandsFrom([act({ action: "go", block: "b3" }), act({ action: "move", block: "b9", at: "2026-12-30T15:00" })], "", facts), null, "half a request isn't acted on");
  assert.equal(commandsFrom(Array.from({ length: 6 }, () => act({})), "", facts), null);
  assert.deepEqual(commandsFrom([], "", facts), []);
});

test("answers are plain and short", () => {
  assert.equal(plainAnswer("**Tomorrow** you have Bass, 4:00–5:00\u202fPM — that’s it 🎸"), "Tomorrow you have Bass, 4:00-5:00 PM, that's it");
  assert.equal(plainAnswer("See https://example.com/x now"), "See now");
  for (const s of [null, "", "  ", "🎸"]) assert.equal(plainAnswer(s), null);
  const long = plainAnswer("This is a sentence. ".repeat(60))!;
  assert.ok(long.length <= 640 && long.endsWith("sentence."));
  assert.ok(plainAnswer("word ".repeat(300))!.length <= 643);
});

test("tasks can be moved, ticked off or explained", () => {
  const text = "i was busy today, i'll do it tmr";
  const trees = { id: "k2", title: "Trees", category_id: "l" };
  const amp = { id: "k5", title: "Fix the amp", category_id: "b" };
  assert.deepEqual(one({ action: "task_move", tasks: ["t2"], day: "2026-12-30", reason: "i was busy today" }, text), { do: "tasks", tasks: [trees], day: "2026-12-30", reason: "i was busy today" });
  assert.deepEqual(one({ action: "task_move", tasks: ["t2", "t5", "t2"], day: "2026-12-29", reason: "Too tired" }, text), { do: "tasks", tasks: [trees, amp], day: "2026-12-29" }, "a made-up reason is dropped");
  assert.deepEqual(one({ action: "task_done", tasks: ["t5"] }), { do: "tasks", tasks: [amp], done: true });
  assert.deepEqual(one({ action: "task_note", tasks: ["t2"], reason: "I was busy today" }, text), { do: "tasks", tasks: [trees], reason: "I was busy today" });
  for (const a of [
    { action: "task_move", tasks: ["t2"] }, { action: "task_move", tasks: ["t2"], day: "2026-12-28" }, { action: "task_move", tasks: ["t2"], day: "tomorrow" }, { action: "task_move", tasks: ["t2"], day: "2026-13-01" },
    { action: "task_move", tasks: ["t2"], day: "2036-12-30" }, { action: "task_move", tasks: [], day: "2026-12-30" }, { action: "task_move", day: "2026-12-30" }, { action: "task_move", tasks: ["t2", "t9"], day: "2026-12-30" },
    { action: "task_done", tasks: ["t0"] }, { action: "task_done", tasks: ["b1"] }, { action: "task_note", tasks: ["t2"] }, { action: "task_note", tasks: ["t2"], reason: "Too tired" },
  ] as Partial<Action>[]) assert.equal(one(a, text), null, JSON.stringify(a));
});
