// The Tasks tab of the accountability Sheet: where a day's row goes and what it says. Pure (no I/O), so it's
// unit-tested in Node and shared by the sheet-sync Edge Function. Imports keep their .ts extensions for Deno.
//
// Columns A–H are written; I–L are ARRAYFORMULA/MAP columns and never touched:
//   A Date | B Goal | C Task | D Time block | E Status | F Reason | G Minutes | H Logged by

/** What cadence_sheet_day() returns for one (goal, day). */
export interface DaySummary {
  goal: string;
  day: string; // YYYY-MM-DD, the user's local date
  status: "Full" | "Minimum" | "Skipped" | null; // null = nothing to log
  minutes: number;
  task: string;
  time_block: string;
  reason: string | null;
}

/** One existing row of Tasks!A:H. */
export interface SheetRow {
  row: number; // 1-based
  date: number | null; // A as a date serial
  goal: string;
  task: string;
  timeBlock: string;
  status: string;
  note: string; // H's note: Cadence's key lives here
  empty: boolean; // A–H all blank
}

export const LOGGED_BY = "Cadence";
export const FIRST_DATA_ROW = 2;

/** The hidden key in column H's note: one Cadence row per goal per day. */
export function rowKey(s: Pick<DaySummary, "goal" | "day">): string {
  return `cadence:${s.day}:${s.goal}`;
}

const NOTE_TAIL = "Written by Cadence. Keep this note: it's how Cadence finds this row again instead of adding another.";

/** Google Sheets' date serial (days since 1899-12-30) for a YYYY-MM-DD date: the value typing 12/21/2026 into A stores. */
export function dateSerial(day: string): number {
  const [y, m, d] = day.split("-").map(Number);
  return Math.round((Date.UTC(y, m - 1, d) - Date.UTC(1899, 11, 30)) / 864e5);
}

interface CellData {
  effectiveValue?: { numberValue?: number; stringValue?: string; boolValue?: boolean };
  formattedValue?: string;
  note?: string;
}
interface GridData {
  startRow?: number;
  rowData?: { values?: CellData[] }[];
}

/** Rows of a spreadsheets.get grid read of Tasks!A1:H (header included). */
export function parseRows(grid: GridData | undefined): SheetRow[] {
  const start = grid?.startRow ?? 0;
  return (grid?.rowData ?? []).map((r, i) => {
    const v = r.values ?? [];
    const text = (c: number) => (v[c]?.formattedValue ?? v[c]?.effectiveValue?.stringValue ?? "").trim();
    const a = v[0]?.effectiveValue?.numberValue;
    return {
      row: start + i + 1,
      date: typeof a === "number" ? Math.floor(a) : null,
      goal: text(1),
      task: text(2),
      timeBlock: text(3),
      status: text(4),
      note: v[7]?.note ?? "",
      empty: Array.from({ length: 8 }, (_, c) => text(c)).every((t) => t === ""),
    };
  });
}

export function noteKey(note: string): string {
  const first = note.split("\n")[0].trim();
  return first.startsWith("cadence:") ? first : "";
}

export type Placement =
  | { action: "write"; row: number; how: "keyed" | "planned" | "new"; existing: SheetRow | null }
  | { action: "skip"; reason: string };

/**
 * Where a day's row goes:
 * 1. the row whose H note carries this day's key (Cadence wrote it before) → update it;
 * 2. nothing to log → leave the Sheet alone;
 * 3. a Planned row for this goal and date that Cadence hasn't claimed → take it over;
 * 4. the first row from 2 down with A–H blank (gaps get reused), else the row after the last.
 */
export function placeRow(rows: SheetRow[], s: DaySummary): Placement {
  const key = rowKey(s);
  const keyed = rows.find((r) => r.row >= FIRST_DATA_ROW && noteKey(r.note) === key);
  if (keyed) {
    return s.status ? { action: "write", row: keyed.row, how: "keyed", existing: keyed } : { action: "skip", reason: "nothing to log; row left as it is" };
  }
  if (!s.status) return { action: "skip", reason: "nothing to log" };
  const serial = dateSerial(s.day);
  const planned = rows.find(
    (r) => r.row >= FIRST_DATA_ROW && r.date === serial && r.goal === s.goal && r.status === "Planned" && !noteKey(r.note),
  );
  if (planned) return { action: "write", row: planned.row, how: "planned", existing: planned };
  const data = rows.filter((r) => r.row >= FIRST_DATA_ROW);
  const gap = data.find((r) => r.empty);
  const next = gap ? gap.row : Math.max(FIRST_DATA_ROW - 1, ...data.map((r) => r.row)) + 1;
  return { action: "write", row: next, how: "new", existing: null };
}

type Cell = { userEnteredValue?: { stringValue?: string; numberValue?: number }; note?: string };
const str = (s: string): Cell => (s ? { userEnteredValue: { stringValue: s } } : {});
const num = (n: number): Cell => ({ userEnteredValue: { numberValue: n } });

/**
 * The spreadsheets.batchUpdate requests that write A–H of `row` in one atomic call: the values and the key
 * note land together or not at all. A–G and H are separate updateCells so only H's note is replaced (a note
 * you put on A–G stays). Blank cells are cleared. A taken-over Planned row keeps its Task and Time block when
 * Cadence has none to put there.
 */
export function rowRequests(sheetId: number, rowCount: number, row: number, s: DaySummary, existing: SheetRow | null): object[] {
  const range = (c0: number, c1: number) => ({ sheetId, startRowIndex: row - 1, endRowIndex: row, startColumnIndex: c0, endColumnIndex: c1 });
  const values: Cell[] = [
    num(dateSerial(s.day)),
    str(s.goal),
    str(s.task || existing?.task || ""),
    str(s.time_block || existing?.timeBlock || ""),
    str(s.status ?? ""),
    str(s.status === "Skipped" ? s.reason ?? "" : ""),
    s.minutes > 0 ? num(s.minutes) : {},
  ];
  const requests: object[] = [];
  if (row > rowCount) requests.push({ appendDimension: { sheetId, dimension: "ROWS", length: row - rowCount } });
  requests.push(
    { updateCells: { range: range(0, 7), rows: [{ values }], fields: "userEnteredValue" } },
    {
      updateCells: {
        range: range(7, 8),
        rows: [{ values: [{ ...str(LOGGED_BY), note: `${rowKey(s)}\n${NOTE_TAIL}` }] }],
        fields: "userEnteredValue,note",
      },
    },
  );
  return requests;
}

/** Goals!A2:A10 as names, from a grid read. */
export function parseGoals(grid: GridData | undefined): string[] {
  return (grid?.rowData ?? []).map((r) => (r.values?.[0]?.formattedValue ?? "").trim()).filter(Boolean);
}

/** A1 range on a tab, quoted for names with spaces. */
export function a1(tab: string, range: string): string {
  return `'${tab.replace(/'/g, "''")}'!${range}`;
}
