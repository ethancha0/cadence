// The text message provider, behind send() and parseInbound(). Moving to Twilio means changing this file and its secrets.
// Pure apart from fetch, so `node --test` can run it.
import { sameSecret } from "./server.ts";

export interface MessengerConfig {
  keyId: string;
  secretKey: string;
  from: string; // the Sendblue number, E.164
}

export type SendResult =
  | { ok: true; handle: string | null }
  /** `permanent`: the provider refused this message, so sending it again can't help. */
  | { ok: false; error: string; permanent: boolean };

const SEND_URL = "https://api.sendblue.com/api/send-message";
const TIMEOUT_MS = 15_000;

/** Reads the provider's secrets, or throws naming the ones that are missing. */
export function messengerConfig(get: (name: string) => string | undefined): MessengerConfig {
  const names = ["SENDBLUE_API_KEY_ID", "SENDBLUE_API_SECRET_KEY", "SENDBLUE_FROM_NUMBER"];
  const [keyId, secretKey, from] = names.map((n) => get(n)?.trim());
  const missing = names.filter((n) => !get(n)?.trim());
  if (!keyId || !secretKey || !from) throw new Error(`Set the Edge Function secret${missing.length > 1 ? "s" : ""} ${missing.join(", ")}.`);
  return { keyId, secretKey, from };
}

/** Provider errors can quote the phone number. They end up in logs and Settings, so take it out. */
export function hideNumbers(s: string): string {
  return s.replace(/\+?\d[\d\s().-]{7,}\d/g, "(number hidden)");
}

interface SendblueReply {
  status?: string;
  message_handle?: string | null;
  error_code?: number | null;
  error_message?: string | null;
  error_reason?: string | null;
  message?: string;
}

/** Sends one text. Resolves either way: a failure is an answer the queue stores, not an exception. */
export async function send(cfg: MessengerConfig, to: string, content: string, http: typeof fetch = fetch): Promise<SendResult> {
  let res: Response;
  try {
    res = await http(SEND_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", "sb-api-key-id": cfg.keyId, "sb-api-secret-key": cfg.secretKey },
      body: JSON.stringify({ number: to, from_number: cfg.from, content }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch (e) {
    return { ok: false, permanent: false, error: `Couldn't reach Sendblue: ${hideNumbers(e instanceof Error ? e.message : String(e))}` };
  }
  const reply = ((await res.json().catch(() => null)) ?? {}) as SendblueReply;
  const refused = reply.status === "ERROR" || reply.status === "DECLINED" || Boolean(reply.error_code);
  if (res.ok && !refused) return { ok: true, handle: reply.message_handle || null };

  const why = hideNumbers(reply.error_reason || reply.error_message || reply.message || res.statusText || "no reason given");
  if (res.status === 401) return { ok: false, permanent: true, error: `Sendblue didn't accept the API keys. Check SENDBLUE_API_KEY_ID and SENDBLUE_API_SECRET_KEY. (${why})` };
  const permanent = reply.status === "DECLINED" || (res.status >= 400 && res.status < 500 && res.status !== 408 && res.status !== 429);
  return { ok: false, permanent, error: `Sendblue ${res.ok ? "error" : res.status}: ${why}` };
}

export interface InboundText {
  from: string;
  text: string;
  /** The provider's id for it, the same each time it delivers the same text. */
  handle: string;
}

const TOLERANCE_S = 300;

/**
 * Reads a receive webhook: "unsigned" unless `X-Sendblue-Signature` (t=<unix seconds>,v1=<hex>) is a fresh HMAC of the raw
 * body, null for something that isn't a text from one person to us. https://docs.sendblue.com/getting-started/webhooks
 */
export async function parseInbound(raw: string, headers: Headers, secret: string, now = Date.now()): Promise<InboundText | "unsigned" | null> {
  const parts = Object.fromEntries((headers.get("x-sendblue-signature") ?? "").split(",").map((p) => p.split("=").map((x) => x.trim())));
  if (!/^\d{1,12}$/.test(parts.t ?? "") || !/^[0-9a-f]{64}$/i.test(parts.v1 ?? "")) return "unsigned";
  if (Math.abs(now / 1000 - Number(parts.t)) > TOLERANCE_S) return "unsigned";
  const utf8 = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", utf8.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, utf8.encode(`${parts.t}.${raw}`)));
  if (!sameSecret(Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join(""), parts.v1.toLowerCase())) return "unsigned";

  let m: { is_outbound?: boolean; group_id?: string | null; from_number?: string; content?: string | null; message_handle?: string };
  try {
    m = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!m || m.is_outbound || m.group_id || !m.from_number || !m.message_handle) return null;
  return { from: m.from_number, text: m.content ?? "", handle: m.message_handle };
}
