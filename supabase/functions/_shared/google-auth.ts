// A Google access token for a service account, signed with WebCrypto (no dependencies), so it runs in
// Deno (Edge Functions) and in Node tests alike.

export interface ServiceAccount {
  client_email: string;
  private_key: string; // PEM, "-----BEGIN PRIVATE KEY-----…"
  token_uri?: string;
}

export const SHEETS_SCOPE = "https://www.googleapis.com/auth/spreadsheets";
const TOKEN_URI = "https://oauth2.googleapis.com/token";

const b64url = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const b64urlJson = (o: object) => b64url(new TextEncoder().encode(JSON.stringify(o)));

export function parseServiceAccount(raw: string | undefined): ServiceAccount {
  if (!raw) throw new Error("GOOGLE_SERVICE_ACCOUNT_JSON isn't set on the Edge Function (see the README).");
  let sa: ServiceAccount;
  try {
    sa = JSON.parse(raw);
  } catch {
    throw new Error("GOOGLE_SERVICE_ACCOUNT_JSON isn't valid JSON: paste the whole key file Google gave you.");
  }
  if (!sa.client_email || !sa.private_key?.includes("PRIVATE KEY")) {
    throw new Error("GOOGLE_SERVICE_ACCOUNT_JSON has no client_email or private_key: use a JSON key of the service account.");
  }
  return sa;
}

/** The signed JWT Google's token endpoint exchanges for an access token (RFC 7523). */
export async function signedAssertion(sa: ServiceAccount, scope: string, nowSeconds = Math.floor(Date.now() / 1000)): Promise<string> {
  const der = Uint8Array.from(
    atob(sa.private_key.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\\n|\s/g, "")),
    (c) => c.charCodeAt(0),
  );
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const unsigned = `${b64urlJson({ alg: "RS256", typ: "JWT" })}.${b64urlJson({
    iss: sa.client_email,
    scope,
    aud: sa.token_uri ?? TOKEN_URI,
    iat: nowSeconds,
    exp: nowSeconds + 3600,
  })}`;
  const sig = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned)));
  return `${unsigned}.${b64url(sig)}`;
}

export async function accessToken(sa: ServiceAccount, scope = SHEETS_SCOPE, fetcher: typeof fetch = fetch): Promise<string> {
  const res = await fetcher(sa.token_uri ?? TOKEN_URI, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: await signedAssertion(sa, scope) }),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok || !body.access_token) {
    throw new Error(`Google refused the service account key (${res.status} ${body.error ?? ""} ${body.error_description ?? ""}). Make a new JSON key.`.replace(/\s+/g, " "));
  }
  return body.access_token as string;
}
