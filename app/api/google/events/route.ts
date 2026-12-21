import { isDay, isLocal, nextDay } from "@/lib/capture";
import { accessToken, errorMessage, getConnection, GoogleError, googleConfigured, insertEvent } from "@/lib/google";
import { supabaseConfigured } from "@/lib/supabase/client";
import { createClient } from "@/lib/supabase/server";

// POST /api/google/events — adds one event the user confirmed on the Tasks page to their primary Google calendar.
// Body: { title, start, end, all_day, location, tz }, with local wall-clock times as quick capture suggests them.
export async function POST(request: Request) {
  if (!supabaseConfigured || !googleConfigured) return Response.json({ error: "Google Calendar isn't set up on this server." }, { status: 404 });
  const supabase = await createClient();
  const { data: auth } = await supabase.auth.getClaims();
  if (!auth?.claims) return Response.json({ error: "Signed out" }, { status: 401 });

  const b = (await request.json().catch(() => null)) as Record<string, unknown> | null;
  const title = typeof b?.title === "string" ? b.title.trim().slice(0, 300) : "";
  const allDay = b?.all_day === true;
  const tz = typeof b?.tz === "string" ? b.tz : "";
  const ok = allDay ? isDay(b?.start) && isDay(b?.end) && b.end >= b.start : isLocal(b?.start) && isLocal(b?.end) && b.end > b.start;
  if (!title || !ok || (!allDay && !validZone(tz))) return Response.json({ error: "That event needs a title and an end after its start." }, { status: 400 });
  const location = typeof b?.location === "string" && b.location.trim() ? b.location.trim().slice(0, 300) : null;

  try {
    const conn = await getConnection(supabase);
    if (!conn) return Response.json({ error: "Connect Google Calendar in Settings first.", code: "not-connected" }, { status: 409 });
    const link = await insertEvent(await accessToken(supabase, conn), {
      title,
      location,
      start: b!.start as string,
      // Google's all-day end is exclusive; quick capture's is the last day.
      end: allDay ? nextDay(b!.end as string) : (b!.end as string),
      allDay,
      timeZone: tz,
    });
    return Response.json({ ok: true, link });
  } catch (e) {
    const code = e instanceof GoogleError ? e.code : "error";
    return Response.json({ error: errorMessage(e), code }, { status: code === "read-only" ? 403 : 502 });
  }
}

function validZone(tz: string): boolean {
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return Boolean(tz);
  } catch {
    return false;
  }
}
