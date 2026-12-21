// node --test supabase/functions/_shared/   (Node 22.18+ runs TypeScript directly)
import assert from "node:assert/strict";
import { generateKeyPairSync, createVerify } from "node:crypto";
import test from "node:test";
import { accessToken, signedAssertion } from "./google-auth.ts";
import { dateSerial, type DaySummary, noteKey, parseGoals, parseRows, placeRow, rowKey, rowRequests } from "./sheet.ts";

const day = (over: Partial<DaySummary> = {}): DaySummary => ({
  goal: "LeetCode", day: "2026-12-21", status: "Minimum", minutes: 20, task: "Two Sum", time_block: "1:30–1:50 PM", reason: null, ...over,
});

// A grid read as spreadsheets.get returns it: A as a date serial, the rest formatted, H with an optional note.
const grid = (rows: (null | { a?: number; b?: string; c?: string; d?: string; e?: string; h?: string; note?: string })[]) => ({
  rowData: [
    { values: ["Date", "Goal", "Task", "Time block", "Status", "Reason", "Minutes", "Logged by"].map((t) => ({ formattedValue: t })) },
    ...rows.map((r) =>
      r === null
        ? {}
        : {
            values: [
              r.a == null ? {} : { effectiveValue: { numberValue: r.a }, formattedValue: "Mon Dec 21" },
              { formattedValue: r.b }, { formattedValue: r.c }, { formattedValue: r.d }, { formattedValue: r.e }, {}, {},
              { formattedValue: r.h, note: r.note },
            ],
          },
    ),
  ],
});

test("dateSerial matches Sheets' epoch", () => {
  assert.equal(dateSerial("1899-12-31"), 1);
  assert.equal(dateSerial("2026-12-21"), 46377); // Scorecard!A3 is 46377, the week of Dec 21 2026
});

test("parseRows: 1-based rows, blanks, notes", () => {
  const rows = parseRows(grid([{ a: 46377, b: "Gym", e: "Planned" }, null, { b: "Bass" }]));
  assert.deepEqual(rows.map((r) => [r.row, r.date, r.goal, r.empty]), [[1, null, "Goal", false], [2, 46377, "Gym", false], [3, null, "", true], [4, null, "Bass", false]]);
  assert.equal(parseRows(undefined).length, 0);
});

test("an empty Tasks tab: first write goes to row 2", () => {
  assert.deepEqual(placeRow(parseRows(grid([])), day()), { action: "write", row: 2, how: "new", existing: null });
});

test("appends after the last row, and reuses a blank gap", () => {
  const full = parseRows(grid([{ a: 46370, b: "Gym", e: "Full" }, { a: 46371, b: "Bass", e: "Full" }]));
  assert.equal((placeRow(full, day()) as { row: number }).row, 4);
  const gappy = parseRows(grid([{ a: 46370, b: "Gym", e: "Full" }, null, { a: 46371, b: "Bass", e: "Full" }]));
  assert.equal((placeRow(gappy, day()) as { row: number }).row, 3);
});

test("takes over the Planned row for that goal and date, not another goal's or day's", () => {
  const rows = parseRows(grid([
    { a: 46377, b: "Bass", e: "Planned" },
    { a: 46376, b: "LeetCode", e: "Planned" },
    { a: 46377, b: "LeetCode", c: "Two pointers", d: "7–8 PM", e: "Planned", h: "Check-in" },
  ]));
  const p = placeRow(rows, day());
  assert.equal(p.action === "write" && p.how, "planned");
  assert.equal(p.action === "write" && p.row, 4);
});

test("a row Cadence wrote (key in H's note) is updated in place, even after it stopped being Planned", () => {
  const key = rowKey(day());
  const rows = parseRows(grid([{ a: 46377, b: "LeetCode", e: "Planned" }, { a: 46377, b: "LeetCode", e: "Minimum", h: "Cadence", note: `${key}\nWritten by Cadence.` }]));
  const p = placeRow(rows, day({ status: "Full", minutes: 50 }));
  assert.deepEqual(p.action === "write" && [p.how, p.row], ["keyed", 3]);
  // Same key, sent again (a retry): same row, no duplicate.
  assert.deepEqual(placeRow(rows, day({ status: "Full", minutes: 50 })), p);
});

test("nothing to log: no new row, and a keyed row is left alone", () => {
  assert.equal(placeRow(parseRows(grid([])), day({ status: null })).action, "skip");
  const rows = parseRows(grid([{ a: 46377, b: "LeetCode", e: "Minimum", note: rowKey(day()) }]));
  assert.equal(placeRow(rows, day({ status: null })).action, "skip");
});

test("a Planned row already claimed by Cadence for another key isn't taken", () => {
  const rows = parseRows(grid([{ a: 46377, b: "LeetCode", e: "Planned", note: "cadence:2026-12-20:LeetCode" }]));
  const p = placeRow(rows, day());
  assert.deepEqual(p.action === "write" && [p.how, p.row], ["new", 3]);
});

test("noteKey reads only Cadence's first line", () => {
  assert.equal(noteKey("cadence:2026-12-21:Gym\nWritten by Cadence."), "cadence:2026-12-21:Gym");
  assert.equal(noteKey("remember to stretch"), "");
});

test("rowRequests: A–G values, H with the key note; I–L untouched; blanks cleared", () => {
  const [cells, h] = rowRequests(1, 1000, 5, day({ status: "Skipped", minutes: 0, task: "", time_block: "7:00–8:00 PM", reason: "Something urgent" }), null) as {
    updateCells: { range: { startRowIndex: number; endRowIndex: number; startColumnIndex: number; endColumnIndex: number }; rows: { values: object[] }[]; fields: string };
  }[];
  assert.deepEqual(cells.updateCells.range, { sheetId: 1, startRowIndex: 4, endRowIndex: 5, startColumnIndex: 0, endColumnIndex: 7 });
  assert.deepEqual(cells.updateCells.rows[0].values, [
    { userEnteredValue: { numberValue: 46377 } },
    { userEnteredValue: { stringValue: "LeetCode" } },
    {},
    { userEnteredValue: { stringValue: "7:00–8:00 PM" } },
    { userEnteredValue: { stringValue: "Skipped" } },
    { userEnteredValue: { stringValue: "Something urgent" } },
    {},
  ]);
  assert.equal(cells.updateCells.fields, "userEnteredValue");
  assert.deepEqual(h.updateCells.range, { sheetId: 1, startRowIndex: 4, endRowIndex: 5, startColumnIndex: 7, endColumnIndex: 8 });
  const hv = h.updateCells.rows[0].values[0] as { userEnteredValue: { stringValue: string }; note: string };
  assert.equal(hv.userEnteredValue.stringValue, "Cadence");
  assert.equal(noteKey(hv.note), "cadence:2026-12-21:LeetCode");
  assert.equal(h.updateCells.fields, "userEnteredValue,note");
});

test("rowRequests: reason only on Skipped; minutes as a number; taken-over Planned row keeps its task", () => {
  const existing = parseRows(grid([{ a: 46377, b: "LeetCode", c: "Two pointers", d: "7–8 PM", e: "Planned" }]))[1];
  const [cells] = rowRequests(1, 1000, 2, day({ status: "Full", minutes: 50, task: "", time_block: "", reason: "ignored" }), existing) as {
    updateCells: { rows: { values: object[] }[] };
  }[];
  const v = cells.updateCells.rows[0].values;
  assert.deepEqual(v[2], { userEnteredValue: { stringValue: "Two pointers" } });
  assert.deepEqual(v[3], { userEnteredValue: { stringValue: "7–8 PM" } });
  assert.deepEqual(v[5], {});
  assert.deepEqual(v[6], { userEnteredValue: { numberValue: 50 } });
});

test("rowRequests grows the grid when the row is past the end", () => {
  const reqs = rowRequests(1, 1000, 1001, day(), null) as { appendDimension?: object }[];
  assert.deepEqual(reqs[0].appendDimension, { sheetId: 1, dimension: "ROWS", length: 1 });
  assert.equal((rowRequests(1, 1000, 1000, day(), null) as object[]).length, 2);
});

test("parseGoals", () => {
  assert.deepEqual(parseGoals({ rowData: [{ values: [{ formattedValue: "LeetCode" }] }, {}, { values: [{ formattedValue: " Gym " }] }] }), ["LeetCode", "Gym"]);
});

test("service account JWT: RS256, right claims, verifies with the public key", async () => {
  const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  const sa = { client_email: "cadence@proj.iam.gserviceaccount.com", private_key: pem };
  const jwt = await signedAssertion(sa, "https://www.googleapis.com/auth/spreadsheets", 1_800_000_000);
  const [h, c, sig] = jwt.split(".");
  const dec = (s: string) => JSON.parse(Buffer.from(s, "base64url").toString());
  assert.deepEqual(dec(h), { alg: "RS256", typ: "JWT" });
  assert.deepEqual(dec(c), {
    iss: sa.client_email, scope: "https://www.googleapis.com/auth/spreadsheets", aud: "https://oauth2.googleapis.com/token", iat: 1_800_000_000, exp: 1_800_003_600,
  });
  assert.ok(createVerify("RSA-SHA256").update(`${h}.${c}`).verify(publicKey, Buffer.from(sig, "base64url")));
  // A key pasted with literal \n (as some shells and dashboards do) still works.
  await signedAssertion({ ...sa, private_key: pem.replace(/\n/g, "\\n") }, "x");

  let sent: URLSearchParams | null = null;
  const fake = (async (_url: string, init: RequestInit) => {
    sent = init.body as URLSearchParams;
    return new Response(JSON.stringify({ access_token: "ya29.test" }), { status: 200 });
  }) as typeof fetch;
  assert.equal(await accessToken(sa, undefined, fake), "ya29.test");
  assert.equal(sent!.get("grant_type"), "urn:ietf:params:oauth:grant-type:jwt-bearer");
  const refuse = (async () => new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 })) as unknown as typeof fetch;
  await assert.rejects(accessToken(sa, undefined, refuse), /invalid_grant/);
});
