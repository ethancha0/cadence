// Server-only: reads the calendars switched on in Settings. Shared by /api/calendar and /api/agenda.
import type { SupabaseClient } from "@supabase/supabase-js";
import { isGoogleIcalUrl, normalizeFeeds } from "./calendar";
import { accessToken, calendarEvents, errorMessage, getConnection, googleConfigured } from "./google";
import { eventsInRange } from "./ical";
import type { CalendarResponse } from "./types";

/**
 * The signed-in user's calendars (connected Google account and iCal feeds), expanded to [from, to). A calendar that
 * fails is reported in `calendars`; the others still come back. Only titles and times leave the server; descriptions,
 * locations and attendees are dropped. Throws when the settings can't be read.
 */
export async function loadCalendars(supabase: SupabaseClient, from: Date, to: Date): Promise<CalendarResponse> {
  const { data: row, error } = await supabase.from("day_settings").select("calendars").maybeSingle();
  if (error) throw new Error(error.message);
  const feeds = normalizeFeeds(row?.calendars).filter((f) => !f.off);

  // One access token for every calendar of the connected Google account.
  let google: { token: string } | { error: string } | null = null;
  if (feeds.some((f) => f.google)) {
    try {
      const conn = googleConfigured ? await getConnection(supabase) : null;
      if (!googleConfigured) google = { error: "Google sign-in isn't set up on the server (GOOGLE_CLIENT_ID)" };
      else if (!conn) google = { error: "Google Calendar isn't connected. Connect it in Settings." };
      else google = { token: await accessToken(supabase, conn) };
    } catch (e) {
      google = { error: errorMessage(e) };
    }
  }

  const results = await Promise.all(
    feeds.map(async (f) => {
      if (f.google) {
        if (!google || "error" in google) return { status: { id: f.id, ok: false, error: google?.error }, events: [] };
        try {
          return { status: { id: f.id, ok: true }, events: await calendarEvents(google.token, f.google, f.id, from, to) };
        } catch (e) {
          return { status: { id: f.id, ok: false, error: errorMessage(e) }, events: [] };
        }
      }
      if (!isGoogleIcalUrl(f.url)) return { status: { id: f.id, ok: false, error: "Not a Google Calendar iCal address" }, events: [] };
      try {
        const res = await fetch(f.url, { cache: "no-store", signal: AbortSignal.timeout(10_000) });
        if (!res.ok) return { status: { id: f.id, ok: false, error: `Google answered ${res.status}` }, events: [] };
        return { status: { id: f.id, ok: true }, events: eventsInRange(await res.text(), f.id, from, to) };
      } catch (e) {
        const msg = e instanceof Error && e.name === "TimeoutError" ? "Timed out" : "Couldn't read this calendar";
        return { status: { id: f.id, ok: false, error: msg }, events: [] };
      }
    }),
  );

  return {
    events: results.flatMap((r) => r.events),
    calendars: results.map((r) => r.status),
  };
}
