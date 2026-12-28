// Asks Claude about a text the parser couldn't read, for ../_shared/understand.ts. The same approach as app/api/capture.
import Anthropic from "npm:@anthropic-ai/sdk@^1.23.0";
import { betaZodOutputFormat } from "npm:@anthropic-ai/sdk@^1.23.0/helpers/beta/zod";
import { z } from "npm:zod@^4.3.6";
import { ACTIONS, type Ask } from "../_shared/understand.ts";

const MODEL = "claude-opus-5-6";

const Output = z.object({
  actions: z.array(z.object({
    action: z.enum(ACTIONS),
    block: z.string().nullable(),
    category: z.string().nullable(),
    at: z.string().nullable(),
    minutes: z.number().nullable(),
    days: z.number().nullable(),
    reason: z.string().nullable(),
    tasks: z.array(z.string()).nullable(),
    day: z.string().nullable(),
  })),
  answer: z.string().nullable(),
});

/** null without a key: Cadence then answers with its list of replies, as before. */
export function claude(apiKey: string | undefined, http?: typeof fetch): Ask | null {
  if (!apiKey) return null;
  // A reply is held for a minute before another copy of it can be handled, so both tries have to fit inside that.
  const client = new Anthropic({ apiKey, timeout: 25_000, maxRetries: 1, ...(http && { fetch: http }) });
  return async (system, prompt) => {
    try {
      const r = await client.beta.messages.parse({
        model: MODEL,
        max_tokens: 16000,
        // Reading one text is light work, and someone is waiting for the answer.
        output_config: { effort: "low", format: betaZodOutputFormat(Output) },
        // If a safety classifier declines, Anthropic re-runs the request on its recommended fallback model.
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
        system,
        messages: [{ role: "user", content: prompt }],
      });
      if (r.stop_reason === "end_turn" && r.parsed_output) return r.parsed_output;
      console.error(`Claude gave no usable answer: ${r.stop_reason}`);
    } catch (e) {
      // Never the message: it can quote the request, and so the text.
      if (e instanceof Anthropic.AuthenticationError) console.error("Claude refused ANTHROPIC_API_KEY.");
      else if (e instanceof Anthropic.RateLimitError) console.error("Claude: too many requests.");
      else if (e instanceof Anthropic.APIError) console.error(`Claude API error ${e.status ?? "(network)"}`);
      else console.error(`Claude: ${e instanceof Error ? e.name : "unknown error"}`);
    }
    return null;
  };
}
