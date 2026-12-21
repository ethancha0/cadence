// Google Sheet sync, client side: the Settings form's rules. The sync itself runs in Postgres and the
// sheet-sync Edge Function (supabase/sheet-sync.sql, supabase/functions/sheet-sync).

/**
 * The accountability tracker's goals, offered as suggestions. The Sheet's Goals!A2:A10 is the real list: the
 * Edge Function refuses a goal that isn't there, and Settings shows that error.
 */
export const SHEET_GOAL_SUGGESTIONS = ["LeetCode", "Bass", "Gym", "Cooking", "Money", "Resume & portfolio", "Applications & outreach"];

/** A spreadsheet id from a pasted Sheets URL or a bare id; null if it's neither. Same rule as day_settings.sheet_id. */
export function parseSheetId(raw: string): string | null {
  const s = raw.trim();
  const m = s.match(/\/spreadsheets\/d\/([A-Za-z0-9_-]+)/);
  const id = m ? m[1] : s;
  return /^[A-Za-z0-9_-]{20,100}$/.test(id) ? id : null;
}

/** One row of sheet_sync, as Settings reads it. */
export interface SheetSyncRow {
  goal: string;
  day: string;
  dirty_at: string | null;
  synced_at: string | null;
  sheet_row: number | null;
  last_status: string | null;
  last_error: string | null;
}
