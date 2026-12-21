// Edge Function: write Cadence's dirty days to the Tasks tab of the user's Google Sheet.
//
// Called by Postgres (pg_net, from the triggers and the cron retry in supabase/sheet-sync.sql) with the shared
// secret in `x-cadence-secret`, never by browsers. Deploy with --no-verify-jwt; the secret is the check.
//
// Secrets (supabase secrets set …): CADENCE_SYNC_SECRET (same value as the Vault secret cadence_sheet_sync_secret)
// and GOOGLE_SERVICE_ACCOUNT_JSON (the service account's JSON key; share the Sheet with its client_email as Editor).
// Optional: CADENCE_SHEET_TAB (default "Tasks"), CADENCE_GOALS_RANGE (default "Goals!A2:A10").
// SUPABASE_URL and the secret key (SUPABASE_SECRET_KEYS, or the legacy SUPABASE_SERVICE_ROLE_KEY) are provided by Supabase.
import { createClient } from "npm:@supabase/supabase-js@2";
import { accessToken, parseServiceAccount } from "../_shared/google-auth.ts";
import { a1, type DaySummary, parseGoals, parseRows, placeRow, rowRequests } from "../_shared/sheet.ts";

const TAB = Deno.env.get("CADENCE_SHEET_TAB") ?? "Tasks";
const GOALS = Deno.env.get("CADENCE_GOALS_RANGE") ?? "Goals!A2:A10";
const API = "https://sheets.googleapis.com/v4/spreadsheets";
const MAX_DAYS = 50; // per call; the cron retry picks up the rest

interface Due {
  user_id: string;
  goal: string;
  day: string;
  version: string;
  sheet_id: string;
  sheet_row: number | null;
  summary: DaySummary;
}

function sameSecret(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

/** Google's errors, in words that say what to fix. */
async function sheetsError(res: Response, sheetId: string, email: string): Promise<Error> {
  const body = await res.json().catch(() => ({}));
  const msg: string = body?.error?.message ?? res.statusText;
  if (res.status === 403) return new Error(`No access to the Sheet: share it with ${email} as Editor. (${msg})`);
  if (res.status === 404) return new Error(`No spreadsheet with id ${sheetId}. Check the id in Settings. (${msg})`);
  if (res.status === 400 && /Unable to parse range/i.test(msg)) return new Error(`The Sheet has no "${TAB}" tab, or no ${GOALS}. (${msg})`);
  return new Error(`Google Sheets ${res.status}: ${msg}`);
}

async function writeDay(token: string, email: string, d: Due): Promise<{ row: number | null; note: string }> {
  const auth = { Authorization: `Bearer ${token}` };
  const params = new URLSearchParams({
    includeGridData: "true",
    fields: "sheets(properties(sheetId,title,gridProperties(rowCount)),data(startRow,rowData(values(effectiveValue,formattedValue,note))))",
  });
  params.append("ranges", a1(TAB, "A1:H"));
  params.append("ranges", GOALS);
  const read = await fetch(`${API}/${d.sheet_id}?${params}`, { headers: auth });
  if (!read.ok) throw await sheetsError(read, d.sheet_id, email);
  const book = await read.json();
  const sheets: { properties: { sheetId: number; title: string; gridProperties: { rowCount: number } }; data?: object[] }[] = book.sheets ?? [];
  const tasks = sheets.find((s) => s.properties.title === TAB);
  if (!tasks) throw new Error(`The Sheet has no "${TAB}" tab.`);
  const goalsTab = GOALS.includes("!") ? GOALS.slice(0, GOALS.indexOf("!")).replace(/^'|'$/g, "") : TAB;
  const goals = parseGoals(sheets.find((s) => s.properties.title === goalsTab)?.data?.[0]);

  const s = d.summary;
  if (!goals.includes(s.goal)) {
    throw new Error(`"${s.goal}" isn't one of the goals in ${GOALS} (${goals.join(", ") || "none found"}). Fix the category's goal in Settings.`);
  }
  const place = placeRow(parseRows(tasks.data?.[0]), s);
  if (place.action === "skip") return { row: null, note: place.reason };

  const requests = rowRequests(tasks.properties.sheetId, tasks.properties.gridProperties.rowCount, place.row, s, place.existing);
  const write = await fetch(`${API}/${d.sheet_id}:batchUpdate`, {
    method: "POST",
    headers: { ...auth, "Content-Type": "application/json" },
    body: JSON.stringify({ requests }),
  });
  if (!write.ok) throw await sheetsError(write, d.sheet_id, email);
  return { row: place.row, note: `${place.how} row ${place.row}: ${s.status}` };
}

/** The new secret key if the project has one, else the legacy service_role key (both bypass RLS). */
function serviceKey(): string {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}") as Record<string, string>;
    if (keys.default) return keys.default;
  } catch {
    // Malformed: fall through to the legacy key.
  }
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!legacy) throw new Error("No secret key: Supabase sets SUPABASE_SECRET_KEYS or SUPABASE_SERVICE_ROLE_KEY for Edge Functions.");
  return legacy;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("POST only", { status: 405 });
  const secret = Deno.env.get("CADENCE_SYNC_SECRET");
  if (!secret || !sameSecret(req.headers.get("x-cadence-secret") ?? "", secret)) return new Response("Unauthorized", { status: 401 });

  const db = createClient(Deno.env.get("SUPABASE_URL")!, serviceKey(), { auth: { persistSession: false } });
  const { data: who, error: leaseError } = await db.rpc("cadence_sheet_begin");
  if (leaseError) return Response.json({ error: leaseError.message }, { status: 500 });
  if (!who) return Response.json({ busy: true }); // another run is writing; it picks this day up too

  const log: string[] = [];
  let token: string | null = null;
  let email = "the service account";
  try {
    for (let done = 0; done < MAX_DAYS; ) {
      const { data, error } = await db.rpc("cadence_sheet_next", { who, n: 10 });
      if (error) throw error;
      const due = (data ?? []) as Due[];
      if (!due.length) break;
      for (const d of due) {
        done++;
        try {
          if (!token) {
            const sa = parseServiceAccount(Deno.env.get("GOOGLE_SERVICE_ACCOUNT_JSON"));
            email = sa.client_email;
            token = await accessToken(sa);
          }
          const r = await writeDay(token, email, d);
          log.push(`${d.day} ${d.goal}: ${r.note}`);
          await db.rpc("cadence_sheet_done", { who, uid: d.user_id, g: d.goal, d: d.day, version: d.version, written_row: r.row, status: d.summary.status });
        } catch (e) {
          const msg = e instanceof Error ? e.message : String(e);
          log.push(`${d.day} ${d.goal}: failed: ${msg}`);
          await db.rpc("cadence_sheet_done", { who, uid: d.user_id, g: d.goal, d: d.day, version: d.version, error: msg });
        }
      }
    }
  } catch (e) {
    log.push(`stopped: ${e instanceof Error ? e.message : JSON.stringify(e)}`);
  } finally {
    await db.rpc("cadence_sheet_end", { who });
  }
  console.log(log.join("\n") || "nothing due");
  return Response.json({ log });
});
