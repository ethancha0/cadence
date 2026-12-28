"use client";

import { useCallback, useEffect, useState } from "react";
import { clockTime, sameDay } from "@/lib/day";
import { isoDate, parseIsoDate, shortDate } from "@/lib/format";
import { useStore } from "@/lib/store";
import { createClient } from "@/lib/supabase/client";
import { addDays, parsePhone, type TextRow, type TextSettingsRow, textStatus, type TextStatus } from "@/lib/texts";

const NOT_SET_UP = "Run supabase/text-reminders.sql in the Supabase SQL editor first (see the README).";
const COLUMNS =
  "phone_e164, phone_set_at, remind_morning, morning_at, remind_start, remind_nudge, remind_callout, remind_recap, texts_paused_until";

const DEFAULTS: TextSettingsRow = {
  phone_e164: null, phone_set_at: null, remind_morning: true, morning_at: "08:15:00",
  remind_start: true, remind_nudge: true, remind_callout: true, remind_recap: true, recap_at: null, texts_paused_until: null,
};

type Switch = "remind_morning" | "remind_start" | "remind_nudge" | "remind_callout" | "remind_recap";
const SWITCHES: { key: Switch; label: string; hint: string }[] = [
  { key: "remind_morning", label: "Morning plan", hint: "only on days with nothing planned" },
  { key: "remind_start", label: "Block start", hint: "when a block begins; call-outs count from these" },
  { key: "remind_nudge", label: "10-minute nudge", hint: "if the block hasn't been started" },
  { key: "remind_callout", label: "Call-outs", hint: "after two misses in a row in a category" },
  { key: "remind_recap", label: "Nightly check-in", hint: "how today went, and the tasks you still have" },
];

/** Postgres "undefined column / table / function" means text-reminders.sql hasn't been run. */
function message(e: { code?: string; message?: string } | null): string | null {
  if (!e) return null;
  if (["42703", "42P01", "42883", "PGRST202", "PGRST204", "PGRST205"].includes(e.code ?? "")) return NOT_SET_UP;
  if (e.code === "23505") return "That number can't be used here: another account has it.";
  return e.message ?? String(e);
}

function statusText(s: TextStatus): string {
  switch (s.state) {
    case "off":
      return "Off";
    case "waiting":
      return "Waiting for your first text to Sendblue";
    case "on":
      return "On";
    case "paused":
      return `Paused until ${shortDate(parseIsoDate(s.until).toISOString())}`;
    case "failing":
      return `Not working: ${s.error}`;
  }
}

const when = (ts: string) => (sameDay(ts, new Date()) ? clockTime(ts) : `${shortDate(ts)}, ${clockTime(ts)}`);

function TimeInput({ label, value, disabled, onSave }: { label: string; value: string; disabled: boolean; onSave: (time: string) => void }) {
  return (
    <input
      key={value}
      className="input"
      type="time"
      aria-label={label}
      defaultValue={value}
      disabled={disabled}
      onBlur={(e) => e.target.value && e.target.value !== value && onSave(e.target.value)}
      style={{ width: 130 }}
    />
  );
}

/** Settings → Texts: are my reminders working, and which ones do I get? */
export function TextSettings() {
  const { mode } = useStore();
  const demo = mode !== "supabase";
  const [saved, setSaved] = useState<TextSettingsRow>(DEFAULTS);
  const [texts, setTexts] = useState<TextRow[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [draft, setDraft] = useState<string | null>(null); // null = show the saved number
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [testId, setTestId] = useState<string | null>(null);

  const load = useCallback(async () => {
    const sb = createClient();
    const [current, sent] = await Promise.all([
      sb.from("day_settings").select(`${COLUMNS}, recap_at`).maybeSingle(),
      sb.from("text_messages").select("id, kind, body, status, error, sent_at, created_at").eq("direction", "out").order("created_at", { ascending: false }).limit(20),
    ]);
    // Before text-reminders.sql is run again there's no recap_at, and everything else still works.
    const settings = current.error?.code === "42703" ? await sb.from("day_settings").select(COLUMNS).maybeSingle() : current;
    const error = settings.error ?? sent.error;
    if (error) return setProblem(message(error));
    setSaved({ ...DEFAULTS, ...(settings.data as Partial<TextSettingsRow> | null) });
    setTexts((sent.data as TextRow[] | null) ?? []);
    setLoaded(true);
  }, []);

  const test = texts.find((t) => t.id === testId);
  const testing = Boolean(testId) && !(test && (test.status === "sent" || test.error));

  useEffect(() => {
    if (demo) return;
    // Not a render-time sync: this fetches once, then often enough to follow a test message or notice a new error.
    const first = setTimeout(() => void load(), 0);
    const iv = setInterval(() => void load(), testing ? 2_000 : 30_000);
    return () => {
      clearTimeout(first);
      clearInterval(iv);
    };
  }, [demo, load, testing]);

  const save = async (patch: Partial<TextSettingsRow>) => {
    setBusy(true);
    setProblem(null);
    const sb = createClient();
    const { data: auth } = await sb.auth.getUser();
    const { error } = auth.user
      ? await sb.from("day_settings").upsert({
          user_id: auth.user.id,
          timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
          ...patch,
        })
      : { error: { message: "Signed out" } };
    setBusy(false);
    if (error) {
      setProblem(message(error));
      return false;
    }
    await load();
    return true;
  };

  const savePhone = async (phone: string | null) => {
    if (await save({ phone_e164: phone })) {
      setDraft(null);
      setTestId(null);
    }
  };

  const sendTest = async () => {
    setBusy(true);
    setProblem(null);
    const { data, error } = await createClient().rpc("cadence_text_test");
    setBusy(false);
    if (error) return setProblem(message(error));
    setTestId(data as string);
    await load();
  };

  const off = demo || !loaded || busy;
  const today = isoDate();
  const status = textStatus(saved, texts, today);
  const typed = draft ?? saved.phone_e164 ?? "";
  const parsed = parsePhone(typed);
  const last = texts.find((t) => t.status === "sent");

  return (
    <section>
      <h6>Texts</h6>
      <p className="text-muted small">
        {demo
          ? "Texts you when a block starts, when you haven't started it, and when you keep missing one. Needs Supabase and a Sendblue account (see the README)."
          : "Cadence texts you when a block starts, even with the app closed. Reply GO to start it, a time like 4pm to move it, or SKIP and why. Block reminders name the category only. The nightly check-in names your tasks."}
      </p>

      <div style={{ display: "flex", flexDirection: "column", gap: "var(--space-3)" }}>
        {!demo && loaded && (
          <p className="small" role="status" style={{ margin: 0, color: status.state === "failing" ? "var(--color-accent-700)" : undefined }}>
            <strong>{statusText(status)}</strong>
            {last?.sent_at && (
              <span className="text-muted">
                {" "}
                · Last text {when(last.sent_at)}: {last.body.split("\n")[0]}
              </span>
            )}
          </p>
        )}

        <div className="field">
          <label htmlFor="text-phone">Your phone number</label>
          <div style={{ display: "flex", gap: "var(--space-2)", flexWrap: "wrap" }}>
            <input
              id="text-phone"
              className="input"
              type="tel"
              autoComplete="tel"
              style={{ flex: "1 1 200px" }}
              value={typed}
              disabled={demo || !loaded}
              onChange={(e) => setDraft(e.target.value)}
              placeholder="+1 555 123 4567"
            />
            <button className="btn btn-primary" disabled={off || !parsed || parsed === saved.phone_e164} onClick={() => void savePhone(parsed)}>
              Save
            </button>
            {saved.phone_e164 && (
              <button className="btn btn-ghost" disabled={off} onClick={() => void savePhone(null)}>
                Remove
              </button>
            )}
          </div>
          {typed.trim() && !parsed && (
            <span className="xsmall" style={{ color: "var(--color-accent-700)" }}>
              Enter the full number. Outside the US and Canada, start with + and the country code.
            </span>
          )}
          {status.state === "waiting" && (
            <span className="text-muted xsmall">Text your Sendblue number once from this phone, then send a test message. It can&apos;t text you before that.</span>
          )}
        </div>

        <div className="stack-sm" role="group" aria-label="Which texts to send">
          {SWITCHES.map(({ key, label, hint }) => (
            <div key={key} style={{ display: "flex", alignItems: "center", gap: "var(--space-3)", flexWrap: "wrap" }}>
              <label className="small" style={{ display: "flex", alignItems: "center", gap: "var(--space-2)" }}>
                <input type="checkbox" checked={saved[key]} disabled={off} onChange={(e) => void save({ [key]: e.target.checked })} />
                <span>
                  {label} <span className="text-muted">· {hint}</span>
                </span>
              </label>
              {(key === "remind_morning" || (key === "remind_recap" && saved.recap_at)) && (
                <TimeInput
                  label={`${label} time`}
                  value={(key === "remind_morning" ? saved.morning_at : saved.recap_at!).slice(0, 5)}
                  disabled={off || !saved[key]}
                  onSave={(t) => void save(key === "remind_morning" ? { morning_at: t } : { recap_at: t })}
                />
              )}
            </div>
          ))}
        </div>

        {(demo || saved.phone_e164) && (
          <>
            <div style={{ display: "flex", alignItems: "center", gap: "var(--space-2)", flexWrap: "wrap" }}>
              <span className="small">{status.state === "paused" ? "Paused." : "Pause texts"}</span>
              {status.state === "paused" ? (
                <button className="btn btn-secondary" disabled={off} onClick={() => void save({ texts_paused_until: null })}>
                  Resume now
                </button>
              ) : (
                <>
                  <button className="btn btn-secondary" disabled={off} onClick={() => void save({ texts_paused_until: addDays(today, 1) })}>
                    Until tomorrow
                  </button>
                  <button className="btn btn-secondary" disabled={off} onClick={() => void save({ texts_paused_until: addDays(today, 7) })}>
                    For a week
                  </button>
                </>
              )}
              <label className="small" style={{ display: "flex", alignItems: "center", gap: "var(--space-2)" }}>
                {status.state === "paused" ? "or until" : "Until"}
                <input
                  key={saved.texts_paused_until ?? ""}
                  className="input"
                  type="date"
                  min={addDays(today, 1)}
                  defaultValue={status.state === "paused" ? status.until : ""}
                  disabled={off}
                  onBlur={(e) => e.target.value > today && e.target.value !== saved.texts_paused_until && void save({ texts_paused_until: e.target.value })}
                  style={{ width: 160 }}
                />
              </label>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: "var(--space-3)", flexWrap: "wrap" }}>
              <button className="btn btn-secondary" disabled={off || testing} onClick={() => void sendTest()}>
                Send test message
              </button>
              {testId && (
                <span className="small" role="status" style={{ color: test?.error ? "var(--color-accent-700)" : undefined }}>
                  {testing ? "Sending…" : test?.status === "sent" ? "Sendblue accepted it. It should reach your phone in a few seconds." : test?.error}
                </span>
              )}
            </div>
          </>
        )}

        {problem && (
          <p className="xsmall" style={{ margin: 0, color: "var(--color-accent-700)" }}>
            {problem}
          </p>
        )}
      </div>
    </section>
  );
}
