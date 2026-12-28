import assert from "node:assert/strict";
import { test } from "node:test";
import { blockFor } from "./task-match.ts";

const block = (id: string, label: string, category_id: string | null = null, status: "planned" | "missed" | "skipped" | "started" = "planned", tasks: string[] = []) =>
  ({ id, label, category_id, status, starts_at: "2026-12-28T22:45:00Z", plan: tasks.map((task_id) => ({ task_id, task_title: "", category_id: "", minutes: 0, suggested: 0 })) });
const match = (title: string, blocks: ReturnType<typeof block>[], category_id = "c") => {
  const m = blockFor({ id: "t", title, category_id }, blocks);
  return m && `${m.block.id}${m.sure ? "" : "?"}`;
};

test("sure: assigned to the block, or one title says the other", () => {
  assert.equal(match("Email the dean", [block("a", "Bass"), block("b", "Errands", null, "planned", ["t"])]), "b");
  assert.equal(match("LeetCode: 2 mediums", [block("a", "Bass practice"), block("b", "LeetCode")]), "b");
  assert.equal(match("resume", [block("a", "Fix the resume")]), "a");
});

test("not sure: a shared or nearly shared word, or only the category", () => {
  assert.equal(match("add posture app to resume", [block("a", "resume + portfolio")]), "a?");
  assert.equal(match("testttt bevent", [block("a", "test event")]), "a?");
  assert.equal(match("Learn a solo", [block("a", "Bass practice", "c")]), "a?");
  assert.equal(match("Learn a solo", [block("a", "Bass practice", "c"), block("b", "solo")]), "b"); // the better match wins
});

test("none: nothing in common, small words only, or the block didn't happen", () => {
  assert.equal(match("pay for room key", [block("a", "job apply tools"), block("b", "time for a run", "x")]), null);
  assert.equal(match("LeetCode", [block("a", "LeetCode", "c", "missed"), block("b", "LeetCode", "c", "skipped")]), null);
  assert.equal(match("Email the dean", [block("a", "", null)]), null);
  assert.equal(match("🎸", [block("a", "🎸")]), null);
});
