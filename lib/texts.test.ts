import assert from "node:assert/strict";
import { test } from "node:test";
import { addDays, linkOrigin, parsePhone, type TextRow, textStatus } from "./texts.ts";

test("parsePhone reads US numbers and international ones", () => {
  for (const s of ["(555) 000-0002", "555.000.0002", "1 555 000 0002", "+1 555 000 0002"]) assert.equal(parsePhone(s), "+15550000002", s);
  assert.equal(parsePhone("+44 20 7946 0000"), "+442079460000");
});

test("parsePhone refuses what it can't be sure of", () => {
  for (const s of ["", "555 0002", "44 20 7946 0000", "+0 555 000 0002", "555-000-0002 ext 4", "call me", "+1234567890123456"]) assert.equal(parsePhone(s), null, s);
});

test("links need an address a phone can open", () => {
  assert.equal(linkOrigin("https://cadence.example"), "https://cadence.example");
  assert.equal(linkOrigin("http://localhost:3000"), null);
  assert.equal(linkOrigin("http://192.168.1.4:3000"), null);
  assert.equal(linkOrigin("null"), null);
});

const settings = { phone_e164: "+15550000002", phone_set_at: "2026-12-27T10:00:00Z", texts_paused_until: null };
const text = (at: string, more: Partial<TextRow> = {}): TextRow => ({ id: at, kind: "start", body: "Bass now", status: "sent", error: null, sent_at: at, created_at: at, ...more });
const status = (s: Partial<typeof settings> | { texts_paused_until: string } | { phone_e164: null }, texts: TextRow[] = []) => textStatus({ ...settings, ...s }, texts, "2026-12-27");

test("status: off, waiting, on", () => {
  assert.deepEqual(status({ phone_e164: null }, [text("2026-12-27T11:00:00Z")]), { state: "off" });
  assert.deepEqual(status({}), { state: "waiting" });
  assert.deepEqual(status({}, [text("2026-12-27T09:00:00Z")]), { state: "waiting" }, "a text to the previous number doesn't count");
  assert.deepEqual(status({}, [text("2026-12-27T11:00:00Z")]), { state: "on" });
});

test("status: the newest text with an outcome decides", () => {
  const failed = text("2026-12-27T12:00:00Z", { status: "failed", error: "Sendblue 400: no" });
  const retrying = text("2026-12-27T12:00:00Z", { status: "queued", error: "Sendblue 500: later" });
  const fresh = text("2026-12-27T13:00:00Z", { status: "queued" });
  const sent = text("2026-12-27T11:00:00Z");
  assert.deepEqual(status({}, [failed, sent]), { state: "failing", error: "Sendblue 400: no" });
  assert.deepEqual(status({}, [retrying, sent]), { state: "failing", error: "Sendblue 500: later" });
  assert.deepEqual(status({}, [fresh, sent]), { state: "on" });
});

test("status: a pause ends on its date", () => {
  assert.deepEqual(status({ texts_paused_until: "2026-12-28" }, [text("2026-12-27T11:00:00Z")]), { state: "paused", until: "2026-12-28" });
  assert.deepEqual(status({ texts_paused_until: "2026-12-27" }), { state: "waiting" });
});

test("addDays crosses months and years", () => {
  assert.equal(addDays("2026-12-27", 7), "2027-01-03");
  assert.equal(addDays("2027-03-14", 1), "2027-03-15");
});
