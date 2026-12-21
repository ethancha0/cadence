// node --test supabase/functions/cadence-mcp/   (Node 22.18+ runs TypeScript directly)
import assert from "node:assert/strict";
import test from "node:test";
import { levelOf, missingColumn, onAdd, onComplete, requested } from "./level.ts";

test("levelOf reads done_full", () => {
  assert.equal(levelOf(true), "full");
  assert.equal(levelOf(false), "minimum");
  assert.equal(levelOf(null), null);
  assert.equal(levelOf(undefined), null); // project without the column
});

test("requested: level, the older full flag, or neither", () => {
  assert.equal(requested("full", undefined), "full");
  assert.equal(requested(undefined, true), "full");
  assert.equal(requested(undefined, false), "minimum");
  assert.equal(requested("minimum", false), "minimum");
  assert.equal(requested(undefined, undefined), undefined);
  assert.throws(() => requested("full", false), /disagree/);
});

test("onComplete without a level writes nothing, as before levels existed", () => {
  assert.deepEqual(onComplete({ synced: true, stored: null }), {});
  assert.deepEqual(onComplete({ synced: false, stored: null }), {});
  assert.deepEqual(onComplete({ synced: true, stored: undefined }), {});
});

test("onComplete in a synced category writes the level asked for", () => {
  assert.deepEqual(onComplete({ synced: true, level: "full", stored: null }), { value: true });
  assert.deepEqual(onComplete({ synced: true, level: "minimum", stored: null }), { value: false });
  // Already that level: no write.
  assert.deepEqual(onComplete({ synced: true, level: "full", stored: true }), {});
  // Overrides the level it was added with.
  assert.deepEqual(onComplete({ synced: true, level: "minimum", stored: true }), { value: false });
});

test("onComplete keeps the level a task was added with", () => {
  assert.deepEqual(onComplete({ synced: true, stored: true }), {});
  assert.deepEqual(onComplete({ synced: true, stored: false }), {});
});

test("onComplete outside a synced category keeps no level, like the app", () => {
  assert.deepEqual(onComplete({ synced: false, level: "full", stored: null }), { note: "This category doesn't sync to the Google Sheet, so the level isn't kept." });
  // A level left over from when the category synced is cleared, as setTaskDone does.
  assert.deepEqual(onComplete({ synced: false, stored: true }), { value: null });
});

test("onAdd stores a level only for synced categories", () => {
  assert.deepEqual(onAdd({ synced: true }), {});
  assert.deepEqual(onAdd({ synced: true, level: "full" }), { value: true });
  assert.deepEqual(onAdd({ synced: true, level: "minimum" }), { value: false });
  assert.equal(onAdd({ synced: false, level: "full" }).value, undefined);
  assert.match(onAdd({ synced: false, level: "full" }).note ?? "", /doesn't sync/);
});

test("missingColumn spots a project without the column", () => {
  assert.ok(missingColumn({ code: "42703", message: "column tasks.done_full does not exist" }));
  assert.ok(missingColumn({ code: "PGRST204", message: "Could not find the 'done_full' column of 'tasks' in the schema cache" }));
  assert.ok(missingColumn({ message: "column planned_sessions.google_event_id does not exist" }, "google_event_id"));
  assert.ok(!missingColumn(null));
  assert.ok(!missingColumn({ code: "42501", message: "permission denied for table tasks" }));
});
