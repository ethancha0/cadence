import assert from "node:assert/strict";
import test from "node:test";
import type { PlanItem, Task } from "../../../lib/types.ts";
import { minutesLeft, startBlocks, topTasks } from "./plan.ts";

const NOW = Date.parse("2026-12-27T20:00:00Z");
const at = (min: number) => new Date(NOW + min * 6e4).toISOString();
const task = (id: string, more: Partial<Task> = {}): Task => ({
  id, category_id: "leet", title: id, priority: "medium", due_date: null, done_at: null, created_at: at(-9999), updated_at: at(-9999), ...more,
});
const item = (id: string, minutes = 0): PlanItem => ({ task_id: id, task_title: id, category_id: "leet", minutes, suggested: minutes });
const ctx = { lastSession: null, daysSinceTouched: () => null };
const block = (from: number, to: number, plan: PlanItem[] = []) => ({ category_id: "leet", plan, starts_at: at(from), ends_at: at(to) });
const total = (b: PlanItem[]) => b.reduce((a, i) => a + i.minutes, 0);
const many = Array.from({ length: 8 }, (_, i) => task(`t${i}`));

test("topTasks: one task per 35 minutes, most pressing first, from the category", () => {
  const open = [task("a"), task("b", { priority: "high" }), task("c", { category_id: "bass", priority: "high" })];
  assert.deepEqual(topTasks(open, 30, "leet").map((t) => t.id), ["b"]);
  assert.deepEqual(topTasks(open, 70, "leet").map((t) => t.id), ["b", "a"]);
  assert.equal(topTasks(many, 480, null).length, 4);
});

test("minutesLeft: full length before it starts, floored to 5 after", () => {
  assert.equal(minutesLeft(block(10, 70), NOW), 60);
  assert.equal(minutesLeft(block(-2, 58), NOW), 55);
  assert.equal(minutesLeft(block(-60, -1), NOW), 0);
});

test("assigned tasks win over the category's top ones", () => {
  assert.deepEqual(startBlocks(block(0, 60, [item("t5"), item("t6")]), many, ctx, NOW).map((b) => b.task_id).sort(), ["t5", "t6"]);
  assert.equal(startBlocks(block(0, 60), many, ctx, NOW).length, 1);
});

test("done or deleted tasks are left out, and none at all gives no blocks", () => {
  assert.deepEqual(startBlocks(block(0, 60, [item("gone"), item("t1")]), many, ctx, NOW).map((b) => b.task_id), ["t1"]);
  assert.deepEqual(startBlocks(block(0, 60), [], ctx, NOW), []);
});

test("the blocks always fit before the planned end", () => {
  for (const left of [15, 20, 25, 30, 45, 60, 90, 180]) {
    for (let n = 1; n <= 8; n++) {
      const b = startBlocks(block(left - 200, left, many.slice(0, n).map((t) => item(t.id))), many, ctx, NOW);
      assert.ok(b.length >= 1 && total(b) === left, `${n} tasks in ${left} min gave ${total(b)}`);
      assert.ok(b.every((i) => i.minutes >= 10));
    }
  }
});

test("a saved split is kept while it fits, and redone when it starts late", () => {
  const saved = [item("t1", 40), item("t2", 20)];
  assert.deepEqual(startBlocks(block(0, 60, saved), many, ctx, NOW).map((b) => b.minutes), [40, 20]);
  assert.equal(total(startBlocks(block(-30, 30, saved), many, ctx, NOW)), 30);
});
