// Server-only: signs in a caller that sends "Authorization: Bearer <Supabase access token>" instead of cookies.
import { createClient, isAuthRetryableFetchError, type SupabaseClient } from "@supabase/supabase-js";
import { SUPABASE_KEY, SUPABASE_URL } from "./client";

export type BearerResult = { supabase: SupabaseClient } | { status: 401 | 503 };

/** A client that acts as the token's user, so RLS limits it to their rows. 503 means the token couldn't be checked. */
export async function bearerClient(request: Request): Promise<BearerResult> {
  const token = request.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) return { status: 401 };
  const supabase = createClient(SUPABASE_URL, SUPABASE_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
  try {
    const { data, error } = await supabase.auth.getClaims(token);
    if (error) return { status: isAuthRetryableFetchError(error) ? 503 : 401 };
    return data?.claims ? { supabase } : { status: 401 };
  } catch {
    return { status: 401 }; // not a token at all
  }
}
