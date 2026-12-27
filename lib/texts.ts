// Settings → Texts: phone numbers, the status line, and pausing. Pure, no React, so the tests run it directly.
// The reminder job and its columns are in supabase/text-reminders.sql.

/** The text columns of day_settings. */
export interface TextSettingsRow {
  phone_e164: string | null;
  phone_set_at: string | null;
  app_url: string | null;
  remind_morning: boolean;
  morning_at: string; // "HH:MM:SS"
  remind_start: boolean;
  remind_nudge: boolean;
  remind_callout: boolean;
  remind_recap: boolean;
  /** The local day texts come back on, YYYY-MM-DD. */
  texts_paused_until: string | null;
}

export interface TextRow {
  id: string;
  kind: string;
  body: string;
  status: "queued" | "sending" | "sent" | "failed" | "received" | "processed";
  error: string | null;
  sent_at: string | null;
  created_at: string;
}

/**
 * A typed phone number in international format, or null. Ten digits are taken as a US or Canadian number;
 * any other country needs its + and country code.
 */
export function parsePhone(raw: string): string | null {
  const s = raw.trim();
  if (!/^\+?[\d\s().-]+$/.test(s)) return null;
  const digits = s.replace(/\D/g, "");
  const e164 = s.startsWith("+") ? `+${digits}` : digits.length === 10 ? `+1${digits}` : digits.length === 11 && digits[0] === "1" ? `+${digits}` : "";
  return /^\+[1-9]\d{7,14}$/.test(e164) ? e164 : null;
}

/** The origin to put in links, or null for one a phone can't open. */
export function linkOrigin(origin: string): string | null {
  try {
    const u = new URL(origin);
    return u.protocol === "https:" && u.hostname !== "localhost" ? u.origin : null;
  } catch {
    return null;
  }
}

export type TextStatus =
  | { state: "off" | "waiting" | "on" }
  | { state: "paused"; until: string }
  | { state: "failing"; error: string };

/** `texts` is newest first; `today` is the local YYYY-MM-DD. */
export function textStatus(s: Pick<TextSettingsRow, "phone_e164" | "phone_set_at" | "texts_paused_until">, texts: TextRow[], today: string): TextStatus {
  if (!s.phone_e164) return { state: "off" };
  if (s.texts_paused_until && today < s.texts_paused_until) return { state: "paused", until: s.texts_paused_until };
  // Only texts to the current number say anything about it, and one still on its first try says nothing yet.
  const since = s.phone_set_at ? Date.parse(s.phone_set_at) : 0;
  const last = texts.find((t) => Date.parse(t.created_at) >= since && (t.status === "sent" || t.error));
  if (!last) return { state: "waiting" };
  return last.status === "sent" ? { state: "on" } : { state: "failing", error: last.error ?? "" };
}

/** `days` after a local YYYY-MM-DD. */
export function addDays(day: string, days: number): string {
  const [y, m, d] = day.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d + days)).toISOString().slice(0, 10);
}
