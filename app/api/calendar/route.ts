import type { NextRequest } from "next/server";
import { loadCalendars } from "@/lib/load-calendars";
import { supabaseConfigured } from "@/lib/supabase/client";
import { createClient } from "@/lib/supabase/server";

const MAX_RANGE_MS = 15 * 864e5;

// GET /api/calendar?from=<ISO>&to=<ISO> — the signed-in user's calendars (connected Google account and iCal feeds), expanded to that range.
export async function GET(request: NextRequest) {
  if (!supabaseConfigured) return Response.json({ error: "Calendars need Supabase" }, { status: 404 });

  const from = new Date(request.nextUrl.searchParams.get("from") ?? "");
  const to = new Date(request.nextUrl.searchParams.get("to") ?? "");
  if (isNaN(from.getTime()) || isNaN(to.getTime()) || to <= from || to.getTime() - from.getTime() > MAX_RANGE_MS) {
    return Response.json({ error: "Bad range" }, { status: 400 });
  }

  const supabase = await createClient();
  const { data: auth } = await supabase.auth.getClaims();
  if (!auth?.claims) return Response.json({ error: "Signed out" }, { status: 401 });

  try {
    return Response.json(await loadCalendars(supabase, from, to));
  } catch (e) {
    return Response.json({ error: e instanceof Error ? e.message : "Couldn't load calendars" }, { status: 500 });
  }
}
