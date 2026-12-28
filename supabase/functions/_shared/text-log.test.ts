import assert from "node:assert/strict";
import test from "node:test";
import { HEADERS, type LoggedText, textRow, writeTexts } from "./text-log.ts";

const text = (over: Partial<LoggedText> = {}): LoggedText => ({
  id: "m1", user_id: "u1", sheet_id: "s1", at: "2026-12-27T21:45:10", direction: "in", kind: "command", category: "Bass", body: "=busy", status: "processed", about: "recap", minutes: 6, ...over,
});
const values = (t: LoggedText) => textRow(t).values.map((c) => (c.userEnteredValue ? Object.values(c.userEnteredValue)[0] : null));

test("a reply: real date and time cells, the text it answers, and the message as typed", () => {
  assert.deepEqual(values(text()), [46383, 0.90625, "Me", "Reply", "Bass", "=busy", "Nightly check-in", 6, "m1"]);
  assert.deepEqual(textRow(text()).values[5].userEnteredValue, { stringValue: "=busy" }, "never a formula");
  assert.equal(textRow(text()).values.length, HEADERS.length);
});

test("a text from Cadence, and one that didn't go out", () => {
  assert.deepEqual(values(text({ direction: "out", kind: "nudge", category: null, body: "hey", about: null, minutes: null, status: "sent" })).slice(2), ["Cadence", "Nudge", null, "hey", null, null, "m1"]);
  assert.equal(values(text({ direction: "out", kind: "start", status: "failed" }))[3], "Block start (not sent)");
  assert.equal(values(text({ at: "2026-12-27 00:00:00" }))[1], 0, "Postgres's own format, and midnight");
});

test("the first run makes the tab; a later one skips what's there", async () => {
  type Request = { addSheet?: { properties: { sheetId: number } }; appendCells?: { sheetId: number; rows: { values: object[] }[] } };
  const posts: Request[][] = [];
  let sheets: object[] = [{ properties: { sheetId: 0, title: "Tasks" } }];
  const call = async (path: string, body?: object) => {
    if (body) return void posts.push((body as { requests: Request[] }).requests);
    return path.startsWith("/values/") ? { values: [["m1"], []] } : { sheets };
  };
  assert.equal(await writeTexts(call, [text()]), 1);
  const made = posts[0][0].addSheet!.properties.sheetId;
  assert.deepEqual([posts.length, posts[0][1].appendCells!.sheetId, posts[1][0].appendCells!.sheetId], [2, made, made]);

  sheets = [{ properties: { sheetId: 7, title: "Texts" } }];
  assert.equal(await writeTexts(call, [text(), text({ id: "m2" })]), 1);
  assert.equal(posts[2][0].appendCells!.sheetId, 7);
  assert.equal(await writeTexts(call, [text()]), 0);
  assert.equal(posts.length, 3, "nothing new, nothing written");
});
