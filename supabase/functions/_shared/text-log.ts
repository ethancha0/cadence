// The Texts tab of the accountability Sheet: one row per text, both ways (supabase/text-log.sql). The sheet-sync
// Edge Function uses it. No npm: imports, so `node --test` can load it.
import { dateSerial } from "./sheet.ts";

const TEXTS_TAB = "Texts";
export const HEADERS = ["Date", "Time", "From", "Type", "Category", "Message", "Replying to", "Minutes to reply", "Id"];
/** Where the ids are: a text already listed there isn't added again, e.g. after a run that wrote but couldn't report it. */
const ID_RANGE = `${TEXTS_TAB}!I2:I`;

/** What cadence_text_log_next() returns. */
export interface LoggedText {
  id: string;
  user_id: string;
  sheet_id: string;
  at: string; // the user's local time, "2026-12-27T21:56:03"
  direction: "in" | "out";
  kind: string;
  category: string | null;
  body: string;
  status: string;
  about: string | null;
  minutes: number | null;
}

const TYPE: Record<string, string> = {
  morning: "Morning plan", start: "Block start", nudge: "Nudge", end: "Session end", callout: "Call-out", recap: "Nightly check-in",
  ask_reason: "Asked why", reply: "Answer", command: "Reply",
};
const typeOf = (kind: string) => TYPE[kind] ?? kind;

type Cell = { userEnteredValue?: { stringValue: string } | { numberValue: number }; userEnteredFormat?: object };
// As a string value, a text that starts with "=" stays a text.
const words = (s: string | null): Cell => (s ? { userEnteredValue: { stringValue: s } } : {});
const number = (n: number | null, type?: "DATE" | "TIME", pattern?: string): Cell =>
  n === null ? {} : { userEnteredValue: { numberValue: n }, ...(type && { userEnteredFormat: { numberFormat: { type, pattern } } }) };

export function textRow(t: LoggedText): { values: Cell[] } {
  const [day, clock] = t.at.replace(" ", "T").split("T");
  const [h, m] = clock.split(":").map(Number);
  return {
    values: [
      number(dateSerial(day), "DATE", "ddd, mmm d, yyyy"), number((h * 60 + m) / 1440, "TIME", "h:mm am/pm"), words(t.direction === "in" ? "Me" : "Cadence"),
      words(typeOf(t.kind) + (t.status === "failed" ? " (not sent)" : "")), words(t.category), words(t.body), words(t.about && typeOf(t.about)), number(t.minutes), words(t.id),
    ],
  };
}

const headerRow = { values: HEADERS.map((h) => ({ userEnteredValue: { stringValue: h }, userEnteredFormat: { textFormat: { bold: true } } })) };

/** Calls the Sheets API on one spreadsheet: a GET, or a POST when there's a body. Throws what went wrong. */
export type SheetCall = (path: string, body?: object) => Promise<unknown>;

/** Adds texts to the Texts tab, making the tab first if there isn't one. Returns how many were new. */
export async function writeTexts(call: SheetCall, texts: LoggedText[]): Promise<number> {
  const book = (await call("?fields=sheets.properties(sheetId,title)")) as { sheets?: { properties: { sheetId: number; title: string } }[] };
  let tab = book.sheets?.find((s) => s.properties.title === TEXTS_TAB)?.properties.sheetId;
  const written = new Set<string>();
  if (tab === undefined) {
    // The tab and its header go in together, so there's never a tab without one.
    tab = 1 + Math.floor(Math.random() * 2e9);
    await call(":batchUpdate", {
      requests: [
        { addSheet: { properties: { sheetId: tab, title: TEXTS_TAB, gridProperties: { frozenRowCount: 1 } } } },
        { appendCells: { sheetId: tab, rows: [headerRow], fields: "userEnteredValue,userEnteredFormat.textFormat" } },
      ],
    });
  } else {
    const ids = (await call(`/values/${encodeURIComponent(ID_RANGE)}`)) as { values?: string[][] };
    for (const [id] of ids.values ?? []) written.add(id);
  }
  const rows = texts.filter((t) => !written.has(t.id)).map(textRow);
  if (rows.length) await call(":batchUpdate", { requests: [{ appendCells: { sheetId: tab, rows, fields: "userEnteredValue,userEnteredFormat.numberFormat" } }] });
  return rows.length;
}
