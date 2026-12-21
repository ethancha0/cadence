"use client";

import { useCallback, useEffect, useState } from "react";
import { useStore } from "@/lib/store";
import { createClient, SUPABASE_URL } from "@/lib/supabase/client";

type Grant = { client: { id: string; name: string; uri: string }; scopes: string[]; granted_at: string };

/** The address to paste into Claude: the cadence-mcp Edge Function (supabase/functions/cadence-mcp). */
const connectorUrl = () => `${SUPABASE_URL.replace(/\/+$/, "")}/functions/v1/cadence-mcp`;

export function ClaudeSettings() {
  const { mode } = useStore();
  const [grants, setGrants] = useState<Grant[] | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    const { data, error } = await createClient().auth.oauth.listGrants();
    if (error) {
      // 404 / "not enabled" until the OAuth 2.1 server is turned on in the Supabase dashboard.
      setProblem(/not.?(found|enabled)|404/i.test(error.message) ? "Supabase's OAuth server isn't turned on yet: see \"Claude connector\" in the README." : error.message);
      setGrants([]);
      return;
    }
    setProblem(null);
    setGrants((data ?? []) as Grant[]);
  }, []);

  useEffect(() => {
    if (mode !== "supabase") return;
    const t = setTimeout(() => void load(), 0);
    return () => clearTimeout(t);
  }, [mode, load]);

  if (mode !== "supabase") {
    return (
      <section>
        <h6>Claude connector</h6>
        <p className="text-muted small">Lets Claude read your tasks, sessions and notes and add to them. Needs Supabase (see the README).</p>
      </section>
    );
  }

  const copy = async () => {
    await navigator.clipboard.writeText(connectorUrl());
    setCopied(true);
    setTimeout(() => setCopied(false), 1500);
  };

  const revoke = async (clientId: string) => {
    setBusy(true);
    const { error } = await createClient().auth.oauth.revokeGrant({ clientId });
    setBusy(false);
    if (error) return setProblem(error.message);
    await load();
  };

  return (
    <section>
      <h6>Claude connector</h6>
      <p className="text-muted small">
        In Claude, add a custom connector with this address, then sign in to Cadence when Claude asks. Claude can then read your categories, tasks, planned
        sessions, minutes and notes, add tasks, tick them off, plan sessions and file notes.
      </p>
      <div style={{ display: "flex", gap: "var(--space-2)", alignItems: "center" }}>
        <input className="input" readOnly value={connectorUrl()} aria-label="Connector address" onFocus={(e) => e.currentTarget.select()} style={{ flex: 1 }} />
        <button className="btn btn-secondary" onClick={() => void copy()}>
          {copied ? "Copied" : "Copy"}
        </button>
      </div>
      {grants === null ? (
        <p className="text-muted xsmall">Loading connected apps…</p>
      ) : grants.length === 0 ? (
        !problem && <p className="text-muted xsmall">Nothing connected yet.</p>
      ) : (
        grants.map((g) => (
          <div key={g.client.id} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: "var(--space-3)", marginTop: "var(--space-3)" }}>
            <span className="small">
              {g.client.name || "Unnamed app"} <span className="text-muted xsmall">· connected {new Date(g.granted_at).toLocaleDateString()}</span>
            </span>
            <button className="btn btn-ghost" disabled={busy} onClick={() => void revoke(g.client.id)}>
              Disconnect
            </button>
          </div>
        ))
      )}
      {problem && (
        <p className="xsmall" style={{ color: "var(--color-accent-700)" }}>
          {problem}
        </p>
      )}
    </section>
  );
}
