// node --test supabase/functions/_shared/   (Node 22.18+ runs TypeScript directly)
import assert from "node:assert/strict";
import test from "node:test";
import { accessToken, createEvent, eventBody, GCalError, updateEvent } from "./gcal.ts";

const creds = { clientId: "client", clientSecret: "secret" };
const soon = () => new Date(Date.now() + 30 * 60_000).toISOString();
const conn = (over = {}) => ({ user_id: "u1", refresh_token: "refresh", access_token: "cached", access_expires: soon(), ...over });

/** A stand-in for the user's supabase client: one google_connections row (or none), and a log of updates. */
function fakeDb(row: ReturnType<typeof conn> | null, error: { code?: string; message: string } | null = null) {
  const updates: Record<string, unknown>[] = [];
  const asked: string[] = []; // user ids the row was looked up by
  const query = { maybeSingle: async () => ({ data: row, error }), eq: (c: string, v: string) => (asked.push(`${c}=${v}`), query) };
  return {
    updates,
    asked,
    from(table: string) {
      assert.equal(table, "google_connections");
      return {
        select: () => query,
        update: (u: Record<string, unknown>) => ({ eq: async (c: string, v: string) => (updates.push({ ...u, [c]: v }), { error: null }) }),
      };
    },
  };
}

type Call = { url: string; init: RequestInit };
function fakeFetch(...replies: Response[]) {
  const calls: Call[] = [];
  const f = (async (url: string, init: RequestInit) => {
    calls.push({ url: String(url), init });
    const r = replies.shift();
    if (!r) throw new Error(`unexpected fetch ${url}`);
    return r;
  }) as unknown as typeof fetch;
  return { f, calls };
}
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const event = { title: "Bass", description: "Planned in Cadence", start: "2026-12-22T03:00:00Z", end: "2026-12-22T04:00:00Z", timeZone: "America/Los_Angeles", source: "planned_session:p1" };

test("eventBody: a timed event in the user's zone, traced back to Cadence", () => {
  assert.deepEqual(eventBody(event), {
    summary: "Bass",
    description: "Planned in Cadence",
    start: { dateTime: "2026-12-22T03:00:00.000Z", timeZone: "America/Los_Angeles" },
    end: { dateTime: "2026-12-22T04:00:00.000Z", timeZone: "America/Los_Angeles" },
    extendedProperties: { private: { cadence: "planned_session:p1" } },
  });
  const bare = eventBody({ title: "T", start: "2026-12-22T03:00:00-08:00", end: "2026-12-22T03:30:00-08:00", timeZone: "UTC" });
  assert.equal(bare.start.dateTime, "2026-12-22T11:00:00.000Z");
  assert.ok(!("description" in bare) && !("extendedProperties" in bare));
});

test("createEvent posts to the primary calendar with the cached token", async () => {
  const db = fakeDb(conn());
  const { f, calls } = fakeFetch(json({ id: "ev1", htmlLink: "https://calendar.google.com/event?eid=ev1" }));
  assert.deepEqual(await createEvent(db, creds, event, f), { id: "ev1", link: "https://calendar.google.com/event?eid=ev1" });
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /\/calendars\/primary\/events\?fields=id,htmlLink$/);
  assert.equal(calls[0].init.method, "POST");
  assert.equal((calls[0].init.headers as Record<string, string>).Authorization, "Bearer cached");
  assert.deepEqual(JSON.parse(String(calls[0].init.body)), eventBody(event));
  assert.equal(db.updates.length, 0);
});

test("an expiring token is refreshed and cached in the row", async () => {
  const db = fakeDb(conn({ access_expires: new Date(Date.now() + 30_000).toISOString() }));
  const { f, calls } = fakeFetch(json({ access_token: "fresh", expires_in: 3600 }), json({ id: "ev2" }));
  assert.deepEqual(await createEvent(db, creds, event, f), { id: "ev2", link: null });
  assert.equal(calls[0].url, "https://oauth2.googleapis.com/token");
  const form = new URLSearchParams(String(calls[0].init.body));
  assert.deepEqual(Object.fromEntries(form), { client_id: "client", client_secret: "secret", grant_type: "refresh_token", refresh_token: "refresh" });
  assert.equal((calls[1].init.headers as Record<string, string>).Authorization, "Bearer fresh");
  assert.equal(db.updates.length, 1);
  assert.equal(db.updates[0].access_token, "fresh");
  assert.equal(db.updates[0].user_id, "u1");
  assert.ok(Date.parse(String(db.updates[0].access_expires)) > Date.now() + 3500_000);
});

test("no refresh without the OAuth client secrets", async () => {
  const db = fakeDb(conn({ access_token: null, access_expires: null }));
  const { f, calls } = fakeFetch();
  await assert.rejects(accessToken(db, { clientId: "", clientSecret: "" }, conn({ access_token: null }), f), (e: GCalError) => e.code === "not-configured");
  assert.equal(calls.length, 0);
});

test("not connected, or google.sql never run", async () => {
  await assert.rejects(createEvent(fakeDb(null), creds, event, fakeFetch().f), (e: GCalError) => e.code === "not-connected" && /Settings/.test(e.message));
  await assert.rejects(
    createEvent(fakeDb(null, { code: "42P01", message: 'relation "google_connections" does not exist' }), creds, event, fakeFetch().f),
    (e: GCalError) => e.code === "not-connected" && /google\.sql/.test(e.message),
  );
});

test("Google's refusals become messages the user can act on", async () => {
  const cases: [Response, string][] = [
    [new Response("", { status: 401 }), "revoked"],
    [new Response('{"error":{"errors":[{"reason":"insufficientPermissions"}]}}', { status: 403 }), "read-only"],
    [new Response('{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}', { status: 403 }), "api-off"],
    [new Response("oops", { status: 500 }), "error"],
  ];
  for (const [res, code] of cases) {
    await assert.rejects(createEvent(fakeDb(conn()), creds, event, fakeFetch(res).f), (e: GCalError) => e instanceof GCalError && e.code === code);
  }
  const db = fakeDb(conn({ access_expires: null }));
  await assert.rejects(createEvent(db, creds, event, fakeFetch(json({ error: "invalid_grant" }, 400)).f), (e: GCalError) => e.code === "revoked");
  await assert.rejects(createEvent(db, creds, event, fakeFetch(json({ error: "invalid_client" }, 401)).f), (e: GCalError) => e.code === "not-configured");
});

test("updateEvent moves the event and leaves the rest of it alone", async () => {
  const db = fakeDb(conn());
  const { f, calls } = fakeFetch(json({ id: "ev 1", htmlLink: "https://calendar.google.com/x", status: "confirmed" }));
  const r = await updateEvent(db, creds, "ev 1", { start: event.start, end: event.end, timeZone: event.timeZone }, f);
  assert.deepEqual(r, { id: "ev 1", link: "https://calendar.google.com/x" });
  assert.equal(calls[0].init.method, "PATCH");
  assert.match(calls[0].url, /\/calendars\/primary\/events\/ev%201\?/);
  const { start, end } = eventBody(event);
  assert.deepEqual(JSON.parse(String(calls[0].init.body)), { start, end });
  assert.deepEqual(db.asked, [], "a signed-in client relies on row-level security");
});

test("a service-role caller asks for one user's grant", async () => {
  const db = fakeDb(conn());
  await updateEvent(db, creds, "ev1", event, fakeFetch(json({ id: "ev1" })).f, "u1");
  await createEvent(db, creds, event, fakeFetch(json({ id: "ev2" })).f, "u1");
  assert.deepEqual(db.asked, ["user_id=u1", "user_id=u1"]);
});

test("updateEvent says when the event is gone, or Google refuses", async () => {
  for (const res of [new Response("", { status: 404 }), new Response("", { status: 410 }), json({ id: "ev1", status: "cancelled" })]) {
    await assert.rejects(updateEvent(fakeDb(conn()), creds, "ev1", event, fakeFetch(res).f), (e: GCalError) => e.code === "gone");
  }
  await assert.rejects(updateEvent(fakeDb(conn()), creds, "ev1", event, fakeFetch(new Response("", { status: 401 })).f), (e: GCalError) => e.code === "revoked");
});
