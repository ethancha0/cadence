import { AGENDA_HOURS, type Agenda, type AgendaBlock, buildAgenda } from "@/lib/agenda";
import { missingTable } from "@/lib/google";
import { loadCalendars } from "@/lib/load-calendars";
import { bearerClient } from "@/lib/supabase/bearer";
import { SUPABASE_KEY, SUPABASE_URL, supabaseConfigured } from "@/lib/supabase/client";

const reply = (body: object, status = 200) => Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

// GET /api/agenda — what's on now and in the next 24 hours, for the Mac app (mac/). It asks about once a minute and
// counts down by itself in between. Signed in by token only (proxy.ts lets it through).
export async function GET(request: Request) {
  if (!supabaseConfigured) return reply({ error: "The agenda needs Supabase" }, 404);

  const auth = await bearerClient(request);
  if (!("supabase" in auth)) {
    if (auth.status === 503) return reply({ error: "Couldn't check the sign-in" }, 503);
    // Where to sign in. Both values are already public in the web app's JavaScript, and this saves the Mac app a copy.
    return reply({ error: "Signed out", auth: { url: SUPABASE_URL, key: SUPABASE_KEY } }, 401);
  }
  const { supabase } = auth;

  const from = new Date();
  const to = new Date(from.getTime() + AGENDA_HOURS * 36e5);
  try {
    const [calendar, planned, categories] = await Promise.all([
      loadCalendars(supabase, from, to),
      supabase.from("planned_sessions").select("*").gt("ends_at", from.toISOString()).lt("starts_at", to.toISOString()),
      supabase.from("categories").select("id, name"),
    ]);
    // Without supabase/week.sql there are no blocks, but the calendars still work.
    if (planned.error && !missingTable(planned.error)) throw new Error(planned.error.message);
    const names = new Map((categories.data ?? []).map((c) => [c.id as string, c.name as string]));
    return reply(
      buildAgenda({
        ...calendar,
        blocks: (planned.data ?? []) as AgendaBlock[],
        categoryName: (id) => names.get(id),
        from,
        to,
      }) satisfies Agenda,
    );
  } catch (e) {
    console.error("agenda:", e);
    return reply({ error: "Couldn't load the agenda" }, 500);
  }
}
