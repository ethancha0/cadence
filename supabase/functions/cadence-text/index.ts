// Edge Function: send the texts Cadence has queued in text_messages, and act on the replies.
//
// Deploy with --no-verify-jwt: neither caller is signed in, and each path checks its own secret.
//   /          Postgres (pg_net, from cadence_text_kick() in supabase/text-reminders.sql), with the shared secret in
//              `x-cadence-secret`. Reads the Google calendar blocks come from, if one is picked, then sends what's queued.
//   /inbound   Sendblue's receive webhook, signed in `X-Sendblue-Signature`. See inbound.ts.
//
// Secrets (supabase secrets set …): CADENCE_TEXT_SECRET (same value as the Vault secret cadence_text_secret),
// SENDBLUE_API_KEY_ID, SENDBLUE_API_SECRET_KEY, SENDBLUE_FROM_NUMBER and SENDBLUE_WEBHOOK_SECRET (the one given to
// Sendblue with the webhook). GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET let it read and change Google Calendar.
// ANTHROPIC_API_KEY, if set, lets Claude read the replies that aren't one of the usual words.
// SUPABASE_URL and the secret key (SUPABASE_SECRET_KEYS, or the legacy SUPABASE_SERVICE_ROLE_KEY) are provided by Supabase.
//
// Logs name texts by id only: never a phone number or what a text says.
import { createClient } from "npm:@supabase/supabase-js@2";
import { syncBlocks } from "../_shared/calendar-sync.ts";
import { type MessengerConfig, messengerConfig, send, type SendResult } from "../_shared/messenger.ts";
import { sameSecret, serviceKey } from "../_shared/server.ts";
import { claude } from "./claude.ts";
import { inbound } from "./inbound.ts";

const MAX_TEXTS = 50; // per call; the next tick picks up the rest

interface Due {
  id: string;
  number: string;
  body: string;
  try: number;
}

const client = () => createClient(Deno.env.get("SUPABASE_URL")!, serviceKey(), { auth: { persistSession: false } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("POST only", { status: 405 });
  const google = { clientId: Deno.env.get("GOOGLE_CLIENT_ID") ?? "", clientSecret: Deno.env.get("GOOGLE_CLIENT_SECRET") ?? "" };
  if (new URL(req.url).pathname.endsWith("/inbound")) {
    return inbound(req, client(), Deno.env.get("SENDBLUE_WEBHOOK_SECRET")?.trim(), google, claude(Deno.env.get("ANTHROPIC_API_KEY")?.trim()));
  }
  const secret = Deno.env.get("CADENCE_TEXT_SECRET");
  if (!secret || !sameSecret(req.headers.get("x-cadence-secret") ?? "", secret)) return new Response("Unauthorized", { status: 401 });

  const db = client();
  // First, so a block that was just moved isn't texted about at its old time: cadence_text_next() drops those.
  await syncBlocks(db, google);
  let cfg: MessengerConfig | null = null;
  let setup = "";
  try {
    cfg = messengerConfig((name) => Deno.env.get(name));
  } catch (e) {
    setup = e instanceof Error ? e.message : String(e); // stored on each text, so Settings can show it
  }

  const log: string[] = [];
  for (let done = 0; done < MAX_TEXTS; ) {
    // One at a time: a claim lasts 2 minutes, and a slow provider shouldn't use up the claims of texts behind it.
    const { data, error } = await db.rpc("cadence_text_next", { n: 1 });
    if (error) {
      console.error(error.message);
      return Response.json({ error: error.message, log }, { status: 500 });
    }
    const [d] = (data ?? []) as Due[];
    if (!d) break;
    done++;
    const r: SendResult = cfg ? await send(cfg, d.number, d.body) : { ok: false, permanent: false, error: setup };
    const { error: lost } = await db.rpc("cadence_text_done", {
      msg: d.id,
      try: d.try,
      handle: r.ok ? r.handle : null,
      error: r.ok ? null : r.error,
      permanent: r.ok ? false : r.permanent,
    });
    log.push(`${d.id}: ${r.ok ? "sent" : `try ${d.try} failed: ${r.error}`}${lost ? ` (couldn't save that: ${lost.message})` : ""}`);
  }
  console.log(log.join("\n") || "nothing due");
  return Response.json({ log });
});
