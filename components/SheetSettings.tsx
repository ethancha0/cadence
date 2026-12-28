"use client";

import { useCallback, useEffect, useState } from "react";
import { fmtMin } from "@/lib/format";
import { parseSheetId, SHEET_GOAL_SUGGESTIONS, type SheetSyncRow } from "@/lib/sheet";
import { useStore } from "@/lib/store";
import { createClient } from "@/lib/supabase/client";
import type { Category } from "@/lib/types";

const NOT_SET_UP = "Run supabase/sheet-sync.sql in the Supabase SQL editor first (see the README).";

/** Postgres "undefined column / table / function" means sheet-sync.sql hasn't been run. */
function message(e: { code?: string; message?: string } | null): string | null {
  if (!e) return null;
  return ["42703", "42P01", "42883", "PGRST202", "PGRST204", "PGRST205"].includes(e.code ?? "") ? NOT_SET_UP : (e.message ?? String(e));
}

function ago(ts: string): string {
  const m = Math.round((Date.now() - Date.parse(ts)) / 6e4);
  if (m < 1) return "just now";
  if (m < 60) return `${m} min ago`;
  return `${fmtMin(m).replace(" min", "m")} ago`;
}

/** One category's goal and Full threshold. Saved when a field loses focus. */
function CategoryRow({ c }: { c: Category }) {
  const { setCategorySheet } = useStore();
  const [goal, setGoal] = useState(c.sheet_goal ?? "");
  const [full, setFull] = useState(c.sheet_full_minutes == null ? "" : String(c.sheet_full_minutes));

  const save = () => {
    const g = goal.trim() || null;
    const n = full.trim() === "" ? null : Math.max(0, Math.min(1440, Math.round(Number(full))));
    const minutes = Number.isFinite(n) ? n : null;
    if (g === (c.sheet_goal ?? null) && minutes === (c.sheet_full_minutes ?? null)) return;
    setFull(minutes == null ? "" : String(minutes));
    void setCategorySheet(c.id, { sheet_goal: g, sheet_full_minutes: g ? minutes : null });
  };

  return (
    <div style={{ display: "grid", gridTemplateColumns: "minmax(0, 1fr) minmax(0, 1.3fr) 92px", gap: "var(--space-3)", alignItems: "center" }}>
      <span className="small" style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
        {c.name}
      </span>
      <input
        className="input"
        aria-label={`Goal for ${c.name}`}
        list="sheet-goals"
        value={goal}
        placeholder="Not synced"
        onChange={(e) => setGoal(e.target.value)}
        onBlur={save}
        onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
      />
      <input
        className="input"
        aria-label={`Minutes for a Full day of ${c.name}`}
        inputMode="numeric"
        value={full}
        placeholder="—"
        disabled={!goal.trim()}
        onChange={(e) => setFull(e.target.value.replace(/[^0-9]/g, ""))}
        onBlur={save}
        onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
      />
    </div>
  );
}

/** Settings → Google Sheet: which Sheet, which goal each category logs to, and how the last writes went. */
export function SheetSettings() {
  const { mode, activeCategories } = useStore();
  const [sheetId, setSheetId] = useState<string | null>(null);
  const [draft, setDraft] = useState("");
  const [rows, setRows] = useState<SheetSyncRow[]>([]);
  const [problem, setProblem] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [log, setLog] = useState<{ log_texts: boolean; log_texts_error: string | null } | null>(null); // null: supabase/text-log.sql hasn't been run

  const load = useCallback(async () => {
    const sb = createClient();
    const [settings, sync, texts] = await Promise.all([
      sb.from("day_settings").select("sheet_id").maybeSingle(),
      sb.from("sheet_sync").select("goal, day, dirty_at, synced_at, sheet_row, last_status, last_error").order("day", { ascending: false }).limit(30),
      sb.from("day_settings").select("log_texts, log_texts_error").maybeSingle(),
    ]);
    setLog(texts.data);
    setProblem(message(settings.error ?? sync.error));
    const id = (settings.data as { sheet_id?: string | null } | null)?.sheet_id ?? null;
    setSheetId(id);
    setDraft((d) => d || id || "");
    setRows((sync.data as SheetSyncRow[] | null) ?? []);
  }, []);

  useEffect(() => {
    if (mode !== "supabase") return;
    // Not a render-time sync: this fetches once, and again every 30 s so "synced N min ago" and new errors show.
    const first = setTimeout(() => void load(), 0);
    const iv = setInterval(() => void load(), 30_000);
    return () => {
      clearTimeout(first);
      clearInterval(iv);
    };
  }, [mode, load]);

  if (mode !== "supabase") {
    return (
      <section>
        <h6>Google Sheet</h6>
        <p className="text-muted small">
          Logs finished blocks, done tasks and skips to your accountability Sheet. Needs Supabase and a Google service account (see the README).
        </p>
      </section>
    );
  }

  const parsed = parseSheetId(draft);
  const saveSheet = async (id: string | null) => {
    setBusy(true);
    setNote(null);
    const sb = createClient();
    const { data: auth } = await sb.auth.getUser();
    const { error } = auth.user
      ? await sb.from("day_settings").upsert({ user_id: auth.user.id, sheet_id: id, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone })
      : { error: { message: "Signed out" } };
    setBusy(false);
    if (error) return setProblem(message(error));
    setDraft(id ?? "");
    setNote(id ? "Saved. New blocks, done tasks and skips will show up in the Sheet." : "Sync is off.");
    await load();
  };

  const backfill = async () => {
    setBusy(true);
    const { data, error } = await createClient().rpc("cadence_sheet_backfill", { days: 7 });
    setBusy(false);
    if (error) return setProblem(message(error));
    setNote(data ? `Queued ${data} day${data === 1 ? "" : "s"}. They'll be in the Sheet within a minute.` : "Nothing to sync in the last 7 days.");
    await load();
  };

  const saveLog = async (on: boolean) => {
    setBusy(true);
    const sb = createClient();
    const { data: auth } = await sb.auth.getUser();
    const { error } = await sb.from("day_settings").update({ log_texts: on, log_texts_error: null, log_texts_next_at: new Date(0).toISOString() }).eq("user_id", auth.user?.id ?? "");
    setBusy(false);
    if (error) return setProblem(message(error));
    setNote(on ? "On. The texts so far will be in the Sheet within 5 minutes." : "Texts are no longer copied. The rows already there stay.");
    await load();
  };

  const lastSync = rows.map((r) => r.synced_at).filter((t): t is string => Boolean(t)).sort().pop();
  const failing = rows.filter((r) => r.last_error);
  const pending = rows.filter((r) => r.dirty_at && !r.last_error).length;

  return (
    <section>
      <h6>Google Sheet</h6>
      <p className="text-muted small">
        When a block ends, a task is done, or you skip a planned session, Cadence writes it to the Tasks tab of your accountability Sheet: one row per goal per
        day, taking over that day&apos;s Planned row if there is one. Share the Sheet with your service account&apos;s email as Editor (see the README).
      </p>

      <div style={{ display: "flex", flexDirection: "column", gap: "var(--space-3)" }}>
        <div className="field">
          <label htmlFor="sheet-id">Spreadsheet link or id</label>
          <div style={{ display: "flex", gap: "var(--space-2)", flexWrap: "wrap" }}>
            <input
              id="sheet-id"
              className="input"
              style={{ flex: "1 1 260px" }}
              value={draft}
              onChange={(e) => setDraft(e.target.value)}
              placeholder="https://docs.google.com/spreadsheets/d/…/edit"
            />
            <button className="btn btn-primary" disabled={busy || !parsed || parsed === sheetId} onClick={() => void saveSheet(parsed)}>
              Save
            </button>
            {sheetId && (
              <button className="btn btn-ghost" disabled={busy} onClick={() => void saveSheet(null)}>
                Turn off
              </button>
            )}
          </div>
          {draft.trim() && !parsed && (
            <span className="xsmall" style={{ color: "var(--color-accent-700)" }}>
              That isn&apos;t a Google Sheets link. Copy it from the browser&apos;s address bar while the Sheet is open.
            </span>
          )}
        </div>

        {sheetId && (
          <>
            <div>
              <div
                className="text-muted xsmall"
                style={{ display: "grid", gridTemplateColumns: "minmax(0, 1fr) minmax(0, 1.3fr) 92px", gap: "var(--space-3)", marginBottom: 6 }}
              >
                <span>Category</span>
                <span>Goal in the Sheet</span>
                <span>Full at (min)</span>
              </div>
              <div style={{ display: "flex", flexDirection: "column", gap: "var(--space-2)" }}>
                {activeCategories.map((c) => (
                  <CategoryRow key={`${c.id}:${c.sheet_goal ?? ""}:${c.sheet_full_minutes ?? ""}`} c={c} />
                ))}
              </div>
              <datalist id="sheet-goals">
                {SHEET_GOAL_SUGGESTIONS.map((g) => (
                  <option key={g} value={g} />
                ))}
              </datalist>
              <p className="text-muted xsmall" style={{ marginBottom: 0 }}>
                The goal must match a name in the Sheet&apos;s Goals tab exactly. A day reaching &ldquo;Full at&rdquo; minutes is written as Full, otherwise
                Minimum (2 min or a done task). 0 makes any logged day Full; leave it empty to only ever write Minimum. Categories with no goal aren&apos;t synced.
              </p>
            </div>

            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: "var(--space-3)", flexWrap: "wrap" }}>
              <span className="small">
                {lastSync ? `Last written ${ago(lastSync)}` : "Nothing written yet"}
                {pending ? ` · ${pending} waiting` : ""}
              </span>
              <button className="btn btn-secondary" disabled={busy} onClick={() => void backfill()}>
                Sync the last 7 days
              </button>
            </div>
            {log ? (
              <label className="cal-toggle">
                <input type="checkbox" checked={log.log_texts} disabled={busy} onChange={(e) => void saveLog(e.target.checked)} />
                <span className="small">Copy my texts to a Texts tab, both ways, to look for patterns. Anyone who can open the Sheet can read them.</span>
              </label>
            ) : (
              <p className="text-muted xsmall" style={{ margin: 0 }}>
                To copy your texts to the Sheet too, run supabase/text-log.sql in the Supabase SQL editor.
              </p>
            )}
            {log?.log_texts_error && (
              <p className="xsmall" style={{ margin: 0, color: "var(--color-accent-700)" }}>
                Texts: {log.log_texts_error}
              </p>
            )}
            {failing.map((r) => (
              <p key={`${r.goal}:${r.day}`} className="xsmall" style={{ margin: 0, color: "var(--color-accent-700)" }}>
                {r.day} · {r.goal}: {r.last_error}
              </p>
            ))}
          </>
        )}
        {note && (
          <p className="text-muted xsmall" style={{ margin: 0 }}>
            {note}
          </p>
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
