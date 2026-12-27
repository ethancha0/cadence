// Sendblue's receive webhook: check it's really Sendblue, save the reply, act on it, and queue the answer.
import type { Creds } from "../_shared/gcal.ts";
import { hideNumbers, parseInbound } from "../_shared/messenger.ts";
import { type Answer, answer } from "../_shared/replies.ts";
import type { Ask } from "../_shared/understand.ts";

// The supabase-js client, typed loosely as in _shared/replies.ts.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Db = { from(table: string): any; rpc(fn: string, args: Record<string, unknown>): any };

interface Received {
  id: string;
  user_id: string;
  received_at: string;
  state: "new" | "done" | "busy";
}

/**
 * Sendblue sends a webhook again unless it gets a 200, so anything handled, or never going to be, answers 200. The logs
 * name replies by id only: never a phone number or what a text says.
 */
export async function inbound(req: Request, db: Db, secret: string | undefined, google: Creds, ask: Ask | null = null, f: typeof fetch = fetch): Promise<Response> {
  if (!secret) {
    console.error("Set the Edge Function secret SENDBLUE_WEBHOOK_SECRET.");
    return new Response("Not set up", { status: 503 });
  }
  const msg = await parseInbound(await req.text(), req.headers, secret);
  if (msg === "unsigned") return new Response("Unauthorized", { status: 401 });
  if (!msg) return Response.json({ ok: true }); // not a text to us: a group chat, or an echo of our own

  const { data, error } = await db.rpc("cadence_text_receive", { p_number: msg.from, p_handle: msg.handle, p_body: msg.text });
  if (error) {
    console.error(error.message);
    return new Response("Try again", { status: 500 });
  }
  const [m] = (data ?? []) as Received[];
  if (!m) {
    console.log("Ignored a text: it isn't from the phone number saved in Settings.");
    return Response.json({ ok: true });
  }
  if (m.state === "done") return Response.json({ ok: true }); // a repeat
  if (m.state === "busy") return new Response("Still handling the first copy", { status: 503 });

  let a: Answer;
  try {
    a = await answer(db, google, { user_id: m.user_id, body: msg.text, received_at: m.received_at }, f, ask);
  } catch (e) {
    console.error(`${m.id}: ${hideNumbers(e instanceof Error ? e.message : String(e))}`);
    a = { body: "Something went wrong in Cadence, so that may not have worked. Reply TODAY to check, or try again." };
  }
  const { error: lost } = await db.rpc("cadence_text_reply", {
    p_msg: m.id, p_body: a.body, p_kind: a.kind ?? "reply", p_planned: a.planned ?? null, p_session: a.session ?? null,
  });
  if (lost) {
    console.error(`${m.id}: ${lost.message}`);
    return new Response("Try again", { status: 500 });
  }
  console.log(`${m.id}: answered`);
  return Response.json({ ok: true });
}
