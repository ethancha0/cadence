// Google Calendar from the Edge Functions: reads, adds and moves events with the grant the user gave in
// Settings → Connect Google Calendar (the google_connections row, which RLS lets only its owner read). The same OAuth
// client as lib/google.ts, so the function needs GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET as secrets to refresh it.
// No npm: imports, so `node --test` can load it (gcal.test.ts).

const API = "https://www.googleapis.com/calendar/v3";
const TOKEN_URL = "https://oauth2.googleapis.com/token";
const TIMEOUT_MS = 10_000;

export type GCalCode = "not-configured" | "not-connected" | "read-only" | "revoked" | "api-off" | "gone" | "error";

/** Message is safe to show the user. */
export class GCalError extends Error {
  readonly code: GCalCode;
  constructor(message: string, code: GCalCode = "error") {
    super(message);
    this.code = code;
  }
}

export interface Creds {
  clientId: string;
  clientSecret: string;
}

interface Connection {
  user_id: string;
  refresh_token: string;
  access_token: string | null;
  access_expires: string | null;
}

// The supabase-js client, typed loosely so this file needs no npm: import.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Db = { from(table: string): any };
type Fetch = typeof fetch;

/** A timed event. start and end are instants (ISO 8601); timeZone is the user's, so Google shows it in their zone. */
export interface NewEvent {
  title: string;
  description?: string;
  start: string;
  end: string;
  timeZone: string;
  /** Kept in the event's private extended properties, so the event can be traced back to Cadence. */
  source?: string;
}

export function eventBody(e: NewEvent) {
  return {
    summary: e.title,
    ...(e.description && { description: e.description }),
    start: { dateTime: new Date(e.start).toISOString(), timeZone: e.timeZone },
    end: { dateTime: new Date(e.end).toISOString(), timeZone: e.timeZone },
    ...(e.source && { extendedProperties: { private: { cadence: e.source } } }),
  };
}

/**
 * The user's grant, or a GCalError saying why there isn't one. A signed-in user's client only sees their own row.
 * A service-role client sees everyone's, so it must say whose with `userId`.
 */
async function connection(db: Db, userId?: string): Promise<Connection> {
  let q = db.from("google_connections").select("user_id, refresh_token, access_token, access_expires");
  if (userId) q = q.eq("user_id", userId);
  const { data, error } = await q.maybeSingle();
  if (error) {
    if (error.code === "42P01" || error.code === "PGRST205") throw new GCalError("Google Calendar isn't set up (run supabase/google.sql).", "not-connected");
    throw new GCalError(error.message);
  }
  if (!data) throw new GCalError("Google Calendar isn't connected. Connect it in Cadence's Settings.", "not-connected");
  return data;
}

/** A live access token: the cached one if it has more than a minute left, else a refreshed one, cached in the row. */
export async function accessToken(db: Db, creds: Creds, c: Connection, f: Fetch = fetch): Promise<string> {
  if (c.access_token && c.access_expires && Date.parse(c.access_expires) - Date.now() > 60_000) return c.access_token;
  if (!creds.clientId || !creds.clientSecret) {
    throw new GCalError("GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET aren't set on the Edge Function (see the README).", "not-configured");
  }
  const res = await f(TOKEN_URL, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: creds.clientId, client_secret: creds.clientSecret, grant_type: "refresh_token", refresh_token: c.refresh_token }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    if (body.error === "invalid_client") throw new GCalError("Google didn't accept GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET on the Edge Function.", "not-configured");
    if (body.error === "invalid_grant") throw new GCalError("Google access was revoked or has expired. Reconnect in Cadence's Settings.", "revoked");
    throw new GCalError(`Google refused the token refresh (${body.error ?? res.status}).`);
  }
  const expires = new Date(Date.now() + (body.expires_in ?? 3600) * 1000).toISOString();
  // Best effort: a failed cache write only means the next call refreshes again.
  await db.from("google_connections").update({ access_token: body.access_token, access_expires: expires }).eq("user_id", c.user_id);
  return body.access_token;
}

/** What Google's refusal means, as an error the user can act on. */
async function refusal(res: Response): Promise<GCalError> {
  const body = await res.text().catch(() => "");
  if (res.status === 401) return new GCalError("Google access was revoked. Reconnect in Cadence's Settings.", "revoked");
  if (res.status === 403 && /accessNotConfigured|SERVICE_DISABLED/.test(body)) {
    return new GCalError("The Google Calendar API is turned off in the Google Cloud project.", "api-off");
  }
  // Connected before quick capture: the grant only allows reading.
  if (res.status === 403 && /insufficient|PERMISSION|scope/i.test(body)) {
    return new GCalError("Cadence can only read this Google Calendar so far. Reconnect it in Cadence's Settings to let it add events.", "read-only");
  }
  return new GCalError(`Google answered ${res.status}.`);
}

export interface TimedEvent {
  id: string;
  title: string;
  starts_at: string;
  ends_at: string;
  /** What Cadence wrote in NewEvent.source, for an event it made. */
  source: string | null;
  /**
   * The event's own color. "1" to "11": one of Google's first colors. "label": a newer one, such as Radicchio. Which one is
   * in the calendar's settings, which this grant can't read. null: the calendar's color.
   */
  color: string | null;
}

/** Every timed event of one calendar that overlaps [from, to), recurring ones expanded, each with its own id. */
export async function listEvents(db: Db, creds: Creds, calendarId: string, from: Date, to: Date, f: Fetch = fetch, userId?: string): Promise<TimedEvent[]> {
  const tok = await accessToken(db, creds, await connection(db, userId), f);
  const out: TimedEvent[] = [];
  let pageToken = "";
  do {
    const params = new URLSearchParams({
      timeMin: from.toISOString(), timeMax: to.toISOString(), singleEvents: "true", maxResults: "2500",
      fields: "items(id,summary,status,colorId,eventLabelId,start,end,extendedProperties/private/cadence),nextPageToken", ...(pageToken && { pageToken }),
    });
    const res = await f(`${API}/calendars/${encodeURIComponent(calendarId)}/events?${params}`, {
      method: "GET", headers: { Authorization: `Bearer ${tok}` }, signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (res.status === 404) throw new GCalError("The calendar your blocks come from is no longer in your Google account. Pick another in Cadence's Settings.", "gone");
    if (!res.ok) throw await refusal(res);
    const page = (await res.json()) as {
      items?: { id: string; summary?: string; status?: string; colorId?: string; eventLabelId?: string; start?: { dateTime?: string }; end?: { dateTime?: string }; extendedProperties?: { private?: { cadence?: string } } }[];
      nextPageToken?: string;
    };
    // An answer without a list isn't an empty calendar.
    if (!Array.isArray(page.items)) throw new GCalError("Google sent an answer Cadence couldn't read.");
    for (const e of page.items) {
      if (e.status === "cancelled" || !e.start?.dateTime || !e.end?.dateTime) continue; // all-day events have a date instead
      out.push({ id: e.id, title: (e.summary ?? "").trim(), starts_at: e.start.dateTime, ends_at: e.end.dateTime, source: e.extendedProperties?.private?.cadence ?? null, color: e.colorId ?? (e.eventLabelId ? "label" : null) });
    }
    pageToken = page.nextPageToken ?? "";
  } while (pageToken);
  return out;
}

/** Adds the event to one of the user's Google calendars, their primary one unless told otherwise. */
export async function createEvent(db: Db, creds: Creds, e: NewEvent, f: Fetch = fetch, userId?: string, calendarId = "primary"): Promise<{ id: string; link: string | null }> {
  const tok = await accessToken(db, creds, await connection(db, userId), f);
  const res = await f(`${API}/calendars/${encodeURIComponent(calendarId)}/events?fields=id,htmlLink`, {
    method: "POST",
    headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
    body: JSON.stringify(eventBody(e)),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!res.ok) throw await refusal(res);
  const out = (await res.json()) as { id: string; htmlLink?: string };
  return { id: out.id, link: out.htmlLink ?? null };
}

/** Gives an event its calendar's normal color back. */
export async function clearColor(db: Db, creds: Creds, eventId: string, f: Fetch, userId: string, calendarId: string): Promise<void> {
  const tok = await accessToken(db, creds, await connection(db, userId), f);
  const res = await f(`${API}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?eventLabelVersion=1&fields=id`, {
    method: "PATCH",
    headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
    body: JSON.stringify({ eventLabelId: "" }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!res.ok) throw await refusal(res);
}

/** Moves an event to a new time, one date only if it repeats. Its title, description and anything the user changed stay. */
export async function updateEvent(
  db: Db, creds: Creds, eventId: string, e: Pick<NewEvent, "start" | "end" | "timeZone">, f: Fetch = fetch, userId?: string, calendarId = "primary",
): Promise<{ id: string; link: string | null }> {
  const { start, end } = eventBody({ title: "", ...e });
  const tok = await accessToken(db, creds, await connection(db, userId), f);
  const res = await f(`${API}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?fields=id,htmlLink,status`, {
    method: "PATCH",
    headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
    body: JSON.stringify({ start, end }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const gone = () => new GCalError("The event was deleted from Google Calendar, so there was nothing to move.", "gone");
  if (res.status === 404 || res.status === 410) throw gone();
  if (!res.ok) throw await refusal(res);
  const out = (await res.json()) as { id: string; htmlLink?: string; status?: string };
  if (out.status === "cancelled") throw gone(); // Google still answers for a deleted event for a while
  return { id: out.id, link: out.htmlLink ?? null };
}
