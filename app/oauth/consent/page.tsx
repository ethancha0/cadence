import Link from "next/link";
import { redirect } from "next/navigation";
import { AuthShell } from "@/components/AuthShell";
import { supabaseConfigured } from "@/lib/supabase/client";
import { createClient } from "@/lib/supabase/server";

// Supabase Auth's OAuth 2.1 server sends people here (its Authorization Path) when Claude, or another MCP client,
// asks to use their Cadence account. Signed-out visitors are sent to /login first by proxy.ts, which brings them back.
// See "Claude connector" in the README.

/** Authorization ids are opaque tokens; anything else never reaches Supabase (auth-js puts it in a URL path). */
const AUTHORIZATION_ID = /^[A-Za-z0-9_-]{1,200}$/;

const CAN_READ = [
  "your categories and weekly goals",
  "your to-dos",
  "your planned sessions on the Week page, including skips and their reasons",
  "minutes logged per category",
  "your pro and delta notes",
];
const CAN_WRITE = ["add to-dos and mark them done", "plan sessions on the Week page", "add pro and delta notes"];

async function decide(form: FormData) {
  "use server";
  const id = String(form.get("authorization_id") ?? "");
  if (!AUTHORIZATION_ID.test(id)) redirect("/oauth/consent");
  const supabase = await createClient();
  const options = { skipBrowserRedirect: true };
  const { data, error } =
    form.get("decision") === "allow"
      ? await supabase.auth.oauth.approveAuthorization(id, options)
      : await supabase.auth.oauth.denyAuthorization(id, options);
  if (error || !data?.redirect_url) {
    redirect(`/oauth/consent?authorization_id=${id}&error=${encodeURIComponent(error?.message ?? "Supabase didn't return where to go next.")}`);
  }
  // Back to the client with a code (or access_denied), as a 303 from a form post.
  redirect(data.redirect_url);
}

export default async function ConsentPage({ searchParams }: PageProps<"/oauth/consent">) {
  const params = await searchParams;
  const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v) ?? "";
  const id = one(params.authorization_id);
  const failed = one(params.error);

  if (!supabaseConfigured) {
    return <AuthShell title="Connect Claude" sub="The Claude connector needs Supabase: it's off in local demo mode.">{null}</AuthShell>;
  }
  if (!AUTHORIZATION_ID.test(id)) {
    return (
      <AuthShell title="Connect Claude">
        <p className="small">
          This page opens from Claude when you add Cadence as a connector. Start from there (Settings → Connectors in Claude); the address to use is in Cadence&apos;s{" "}
          <Link href="/settings">Settings</Link>.
        </p>
      </AuthShell>
    );
  }

  const supabase = await createClient();
  const { data: claims } = await supabase.auth.getClaims();
  if (!claims?.claims) redirect(`/login?next=${encodeURIComponent(`/oauth/consent?authorization_id=${id}`)}`);

  const { data, error } = await supabase.auth.oauth.getAuthorizationDetails(id);
  if (error || !data) {
    return (
      <AuthShell title="Connect Claude">
        <p className="msg err">{error?.message ?? "Supabase didn't return this request."}</p>
        <p className="small">The request may have expired or been used already. Go back to Claude and connect again.</p>
      </AuthShell>
    );
  }
  // Already approved for this client and these scopes: Supabase hands back the redirect straight away.
  if (!("authorization_id" in data)) redirect(data.redirect_url);

  const name = data.client.name || "An app";
  const back = (() => {
    try {
      return new URL(data.redirect_uri).host;
    } catch {
      return data.redirect_uri;
    }
  })();

  return (
    <AuthShell title="Connect Claude" sub={`Signed in as ${data.user.email}`}>
      <div className="stack" style={{ gap: "var(--space-4)" }}>
        <p className="small" style={{ margin: 0 }}>
          <strong>{name}</strong> wants to use your Cadence account. It acts as you, so it sees only your data.
        </p>
        <div>
          <h6>It can read</h6>
          <ul className="small" style={{ margin: 0 }}>
            {CAN_READ.map((s) => (
              <li key={s}>{s}</li>
            ))}
          </ul>
        </div>
        <div>
          <h6>It can also</h6>
          <ul className="small" style={{ margin: 0 }}>
            {CAN_WRITE.map((s) => (
              <li key={s}>{s}</li>
            ))}
          </ul>
          <p className="text-muted xsmall" style={{ marginTop: "var(--space-2)" }}>It can&apos;t delete anything, start or end sessions, or change your settings.</p>
        </div>
        <p className="text-muted xsmall" style={{ margin: 0 }}>
          After you choose, you go back to {back}.{data.scope ? ` Scopes: ${data.scope}.` : ""} You can disconnect it any time in Settings.
        </p>
        {failed && <p className="msg err">{failed}</p>}
        <form action={decide} style={{ display: "flex", gap: "var(--space-3)", flexWrap: "wrap" }}>
          <input type="hidden" name="authorization_id" value={data.authorization_id} />
          <button className="btn btn-primary btn-lg" type="submit" name="decision" value="allow">
            Allow
          </button>
          <button className="btn btn-ghost btn-lg" type="submit" name="decision" value="deny">
            Deny
          </button>
        </form>
      </div>
    </AuthShell>
  );
}
