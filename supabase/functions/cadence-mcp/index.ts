// Edge Function: Cadence's remote MCP server, the Claude connector.
//
// Claude signs in through Supabase Auth's OAuth 2.1 server (consent at /oauth/consent in the web app). Every tool
// runs with the caller's access token, so RLS scopes it to that user's rows, as in the web app. Deploy with
// --no-verify-jwt: the discovery documents must answer without a token, and withSupabase verifies it instead.
// Needs supabase/connector.sql. See "Claude connector" in the README.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createMcpHandler } from "npm:@modelcontextprotocol/server@^2.6.0";
import { pipeline } from "npm:@supabase/middleware@^1.0.0";
import { withOAuthProtectedResource, withSupabase } from "npm:@supabase/server@^1.10.0";
import { cadenceServer, type Db } from "./server.ts";

Deno.serve(
  pipeline([withOAuthProtectedResource(), withSupabase({ auth: "user" })], (req, { supabase }) =>
    // onerror: a factory failure would otherwise be a bare 500 with nothing in the function logs.
    createMcpHandler(() => cadenceServer(supabase as unknown as Db), { onerror: (e) => console.error("MCP request failed", e) }).fetch(req),
  ),
);
