import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import test from "node:test";
import { hideNumbers, messengerConfig, send, parseInbound } from "./messenger.ts";

const cfg = { keyId: "id", secretKey: "secret", from: "+15550000001" };
const TO = "+15550000002";
const replying = (status: number, body: unknown, seen: { url?: string; init?: RequestInit } = {}) =>
  (async (url: string, init: RequestInit) => {
    Object.assign(seen, { url, init });
    return new Response(typeof body === "string" ? body : JSON.stringify(body), { status });
  }) as unknown as typeof fetch;

test("send posts the number, line and content with both keys", async () => {
  const seen: { url?: string; init?: RequestInit } = {};
  const r = await send(cfg, TO, "Bass now", replying(202, { status: "QUEUED", message_handle: "h1", error_code: null }, seen));
  assert.deepEqual(r, { ok: true, handle: "h1" });
  assert.equal(seen.url, "https://api.sendblue.com/api/send-message");
  assert.deepEqual(JSON.parse(String(seen.init?.body)), { number: TO, from_number: cfg.from, content: "Bass now" });
  const h = new Headers(seen.init?.headers);
  assert.equal(h.get("sb-api-key-id"), "id");
  assert.equal(h.get("sb-api-secret-key"), "secret");
});

test("a declined message is permanent and says what to change", async () => {
  const r = await send(cfg, TO, "x", replying(400, { status: "DECLINED", error_code: 4007, error_message: "PRE_REPLY_CONTENT_BLOCKED", error_reason: "Links aren't allowed before the first reply" }));
  assert.deepEqual(r, { ok: false, permanent: true, error: "Sendblue 400: Links aren't allowed before the first reply" });
});

test("rate limits, server errors and network failures can be retried", async () => {
  for (const status of [429, 500, 503]) {
    const r = await send(cfg, TO, "x", replying(status, "not json"));
    assert.equal(r.ok, false);
    assert.equal(!r.ok && r.permanent, false, String(status));
  }
  const down = await send(cfg, TO, "x", (async () => { throw new TypeError("fetch failed"); }) as unknown as typeof fetch);
  assert.deepEqual(down, { ok: false, permanent: false, error: "Couldn't reach Sendblue: fetch failed" });
});

test("an error inside a 200 is still a failure", async () => {
  const r = await send(cfg, TO, "x", replying(200, { status: "ERROR", error_code: 5000, error_message: "Line offline" }));
  assert.deepEqual(r, { ok: false, permanent: false, error: "Sendblue error: Line offline" });
});

test("phone numbers never reach the stored error", async () => {
  const r = await send(cfg, TO, "x", replying(400, { error_message: `${TO} is not a verified contact` }));
  assert.equal(!r.ok && r.error, "Sendblue 400: (number hidden) is not a verified contact");
  assert.doesNotMatch(hideNumbers("call (555) 000-0002 now"), /0002/);
  assert.equal(hideNumbers("error 4007 at 12:30"), "error 4007 at 12:30");
});

test("missing secrets are named", () => {
  assert.throws(() => messengerConfig((n) => (n === "SENDBLUE_API_KEY_ID" ? "x" : undefined)), /SENDBLUE_API_SECRET_KEY, SENDBLUE_FROM_NUMBER/);
});

// Signed the way Sendblue's docs show, with node's crypto rather than the code under test.
const hook = { content: "GO", is_outbound: false, from_number: "+15550000002", message_handle: "H1", group_id: "" };
const T = 1_800_000_000;
const signed = (raw: string, secret = "whsec", t = T) =>
  new Headers({ "X-Sendblue-Signature": `t=${t},v1=${createHmac("sha256", secret).update(`${t}.${raw}`).digest("hex")}` });
const read = (raw: string, h: Headers, at = T) => parseInbound(raw, h, "whsec", at * 1000);

test("parseInbound reads a signed text", async () => {
  const raw = JSON.stringify(hook);
  assert.deepEqual(await read(raw, signed(raw)), { from: "+15550000002", text: "GO", handle: "H1" });
  assert.deepEqual(await read(raw, signed(raw), T + 299), { from: "+15550000002", text: "GO", handle: "H1" });
});

test("parseInbound refuses a bad, old or missing signature", async () => {
  const raw = JSON.stringify(hook);
  assert.equal(await read(raw, new Headers()), "unsigned");
  assert.equal(await read(raw, new Headers({ "X-Sendblue-Signature": "t=,v1=" })), "unsigned");
  assert.equal(await read(raw, signed(raw, "other")), "unsigned");
  assert.equal(await read(raw.replace("GO", "DROP"), signed(raw)), "unsigned", "the body was changed");
  assert.equal(await read(raw, signed(raw), T + 301), "unsigned", "a replay");
  const fresh = signed(raw).get("X-Sendblue-Signature")!.replace(`t=${T}`, `t=${T + 600}`);
  assert.equal(await read(raw, new Headers({ "X-Sendblue-Signature": fresh }), T + 600), "unsigned", "a replay with a new time");
});

test("parseInbound skips what isn't a text to us", async () => {
  for (const other of [{ ...hook, is_outbound: true }, { ...hook, group_id: "g1" }, { ...hook, message_handle: "" }, null]) {
    const raw = JSON.stringify(other);
    assert.equal(await read(raw, signed(raw)), null);
  }
  assert.equal(await read("not json", signed("not json")), null);
});
