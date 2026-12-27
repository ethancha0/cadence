// What the Edge Functions that Postgres calls have in common.

/** Compares without stopping at the first difference, so timing says nothing about the secret. */
export function sameSecret(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

/** The new secret key if the project has one, else the legacy service_role key (both bypass RLS). */
export function serviceKey(): string {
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
