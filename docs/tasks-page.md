# Tasks page · single-column redesign · handoff

**Status:** designed, not built. This doc is the build spec.

**Design:** artboard **1 · Chip column pulled in** on the private "Cadence · Tasks page redesign" canvas (https://claude.ai/artifact/HjWuEKsVFuxT6us6UANLdV). Press Play on it to try the filter and checkboxes. Artboards 2 and 3 were alternatives that weren't picked. The canvas uses sample data, including made-up hours in the category tracker.

## Why

The current page puts each category in its own two-column card. That has four problems:
- To answer "what's due next?" you have to read eight cards.
- Every row shows the same "Medium" tag.
- Each card has its own "Completed, older than a day" drawer.
- The category editor takes up the bottom of the page.

The redesign uses **one list sorted by due date, then category**:
- Each due date prints once in a left margin, like a planner.
- Each category is a coloured chip in a column just right of the titles.
- A right-hand rail lists categories with their open count and this week's hours against the weekly goal. The rail also filters the list.

## Layout

```
┌ Tasks (page-title) ───────────────────────────────────────────────────────────────┐
│ ┌ quick add ──────────────────────────────────────────────┐   CATEGORIES   [Manage]│
│ │ Add a task…                [UCI Classes][Medium][date][+ Add]│ All tasks           9│
│ └─────────────────────────────────────────────────────────┘   ● Tomo no Kai  1 open│
│ DUE        TASK                           CATEGORY             ● ZotMeet      1 open│
│ ───────────────────────────────────────────────────────────    ━━━━━━━━━──  3.5 / 5 h│
│ Today    ☐ Week 1 – 5 SWE 121 study       [UCI Classes]    ×   …                   │
│ Wed Dec 2                                                                           │
│ ─────────                                                      Bars: hours logged   │
│ Tomorrow ☐ review aryas pr                [ZotMeet]            this week against    │
│ Thu Dec 3☐ TDM PR                         [Internship Recr.]   each weekly goal.    │
│ …                                                                                   │
│ Done today ☑ 151 assignment 2             [UCI Classes]                             │
│ ⌄ Completed earlier                                       49                        │
└─────────────────────────────────────────────────────────────────────────────────────┘
```

- **Page:** the existing `.main` container (max 1180px). Keep `page-header tight` with the title only. Drop the intro paragraph, or move it into the Manage dialog.
- **Body:** a `flex-wrap: wrap` row with `gap: 56px` (≈ `--space-8` + `--space-4`).
  - **List:** `flex: 999 1 560px; min-width: 0`.
  - **Rail:** `flex: 1 1 260px; max-width: 320px`.
  - Under about 880px the rail wraps below the list. It's not sticky.
- **Row grid:** `112px 20px minmax(0, 380px) minmax(0, 1fr) 32px`, with `gap: 14px` and `padding: 12px 4px`. The five columns are date margin, checkbox, title, chip and delete.
  - The **380px title cap** keeps the chips close to the titles. This was the fix for B's chips sitting at the far right.
  - The chip is `justify-self: start` in the fourth column.
- **Column header:** a 5-column grid like the rows, with the labels "Due", (blank), "Task", "Category", (blank).
  - Text: 11px uppercase, `letter-spacing: .08em`, `--color-neutral-700`.
  - A `1px solid var(--color-text)` rule underneath, like `.table th`.
- **≤ 700px** (a new breakpoint; the 380px cap plus the chip no longer fit):
  - Grid becomes `72px 20px minmax(0,1fr) 32px`.
  - The chip moves under the title (`grid-column: 3; grid-row: 2`).
  - The column header's "Category" label is hidden.

## Ordering and grouping

Open tasks are sorted on four keys, in order:
1. `due_date` ascending, with no date last.
2. Category `position`.
3. Priority, high first.
4. `created_at`.

Add this as `byDueThenCategory(positionOf)` in `lib/format.ts`. Keep `byDueThenPriority`, because Plan uses it.

- **Groups:** a group is a run of rows with the same `due_date`. The date margin shows only on the group's first row. Later rows keep the cell (use `visibility: hidden`) so the columns stay aligned.
- **Row borders:**
  - Inside a group: `color-mix(in srgb, var(--color-text) 7%, transparent)`.
  - On a group's last row: `--color-neutral-500`, so each group reads as a block.
- **Date margin:** two lines. The top line is `--font-heading`, 20px, weight 400. The bottom line is 11px. Add a `dueMargin(due)` helper next to `dueLabel` that returns `[label, sub]`:

| Case | Label | Sub | Colour |
| --- | --- | --- | --- |
| Overdue | `Mon 30` (weekday + day of month) | `2 days late` | `--color-accent-700` |
| Today | `Today` | `Wed Dec 2` | `--color-accent-700` |
| Tomorrow | `Tomorrow` | `Thu Dec 3` | `--color-accent-700` |
| 2–6 days | `Sun 6` | `in 4 days` | `--color-text`; sub `--color-neutral-700` |
| 7+ days | `Dec 18` | `in 16 days` | same |
| None | `No date` | `someday` | same |

- **Done today:** tasks whose `done_at` falls on today's local date go after all open tasks.
  - They form one group whose margin says "Done today", with no top line.
  - The title is struck through, and the title and chip are at 50% opacity.
  - Sort by `done_at` descending.
- **Completed earlier:** all tasks done before today go in **one** `<details>` at the bottom, with the summary "Completed earlier" and a count. This replaces the per-category `task-dropdown`s.
  - It reuses the `.task-dropdown` styles and the same row component.
  - Sort by `done_at` descending.
  - It respects the active filter.
  - Note: today's `isCollapsed` checks `created_at`. The new rule uses `done_at`.

## Components

| Piece | Spec |
| --- | --- |
| **Category chip** | `inline-flex`, 11px, `letter-spacing: .02em`, `padding: 3px 9px`, `border-radius: calc(var(--radius-md) * .75)` (same as `.tag`), `white-space: nowrap`. Fill `var(--cal-<color>-bg)`, text `var(--cal-<color>-fg)`. Those pairs are already ≥ 7:1. Add it as `.cat-chip` in `globals.css` and set the colour with a `--bg/--fg` custom property inline. |
| **Checkbox** | Existing `.check` / `.check.on` with the lucide `Check` icon (12, stroke 2.5). |
| **Title** | 14px. Wraps; no truncation. |
| **Priority** | Not shown on the canvas. Show `<span class="tag tag-accent">High</span>` after the chip **only** for `high`. Don't show Medium or Low. |
| **Delete** | `btn btn-ghost btn-icon`, 32×32, lucide `X` 14, colour `--color-neutral-600`. Opacity 0 until the row is hovered or has focus inside it. Always visible under `@media (hover: none)`. Calls `deleteTask` with no confirmation, as now. |
| **Quick add** | One bordered bar (`1px var(--color-divider)`, `--radius-md`, padding `--space-2`, `margin-bottom: var(--space-8)`) that wraps. Contents: the title `<input class="input">` with a transparent border (border shows on hover) at `flex: 1 1 260px`; then three native controls styled as 36px pills; then `btn btn-primary` "Add" with lucide `Plus`. The pills are a category `<select>` filled with that category's chip colours, a priority `<select>` (High/Medium/Low), and a due `<input type="date">` with lucide `Calendar`. Enter in the title submits. Uses `useNewTask` unchanged. |
| **Rail** | A heading row: `h6` "Categories" on the left, `btn btn-secondary` "Manage" (small: `padding: 5px 11px`) on the right. Then a list of `<button>`s, one for "All tasks" and one per active category in `position` order. |
| **Rail item** | 3-column grid `10px 1fr auto`, `min-height: 44px`, `padding: 8px`, 13px, `--radius-sm`. It holds a dot (8px, `--cal-<color>-sw`), the name, and "N open" (11px, `--color-neutral-700`). "All tasks" shows the total open count and no dot. If the category has a `weekly_goal_minutes`, a second line spans columns 2–3: a 3px bar (track `--color-neutral-200`, fill `--cal-<color>-sw`, width `min(100%, spent / goal)`), then the label `3.5 / 5 h` or `1h 30m / 3h` (`hm` from `lib/week.ts`, 11px). |
| **Rail footnote** | Below a divider, 12px `--color-neutral-700`: "Bars: hours logged this week against each category's weekly goal. Click a category to filter the list." |
| **Manage** | Opens a native `<dialog>` (modal, `showModal()`) containing the existing `CategoryEditor` plus a colour picker per row (see Data). Escape and a close button dismiss it. The bottom-of-page editor is removed. |

**Rail data:** `weekMinutes(categoryId)` from `useStore()`. This is the time actually logged this week from session blocks, the same number as `category_stats.minutes_this_week`. It is *not* the Week page's "placed" timeblock total. That's deliberate: Tasks shows what you did, Week shows what you planned.

## States and interactions

| Element | State | Behaviour |
| --- | --- | --- |
| Row | Hover | Background `color-mix(in srgb, var(--color-text) 3.5%, transparent)`. Delete fades in (120ms). |
| Checkbox | Click | `setTaskDone(id, !done)`. The row moves to Done today, or back into its date group, on the next render. No animation in v1. |
| Rail item | Click | Sets the filter to that category. Clicking the active one again clears it, the same as "All tasks". |
| Rail item | Active | `aria-pressed="true"`, background `color-mix(in srgb, var(--color-accent) 12%, transparent)`, text `--color-accent-800`. |
| Rail item | Hover | `color-mix(in srgb, var(--color-text) 5%, transparent)`. |
| Filter on | List | Shows only that category's rows, including Done today and Completed earlier. Date margins and group borders are recomputed on the filtered rows. The quick-add category preselects the filtered category. |
| Filter | Persistence | Component state only in v1. It resets on reload. |
| Quick add | No title / no categories | Add is `disabled` (existing `canAdd`). |
| Archived category | — | Not in the rail, and its tasks are not in the list. This matches today's `activeCategories`. |

## Empty and edge cases

- **Loading:** keep `<p className="text-muted">Loading…</p>`.
- **No categories:** the quick add is disabled. Under it, show "Add a category first." with a link-style button that opens Manage. The rail shows only "All tasks · 0".
- **No open tasks:** a `.empty-line` reading "Nothing open. Add a task above." Done today and Completed earlier still render if they have rows.
- **Filter with nothing open:** "Nothing open in {name}."
- **Long titles:** they wrap inside the 380px column, and the chip stays aligned to the top row (`align-items: center` is fine for one or two lines; use `start` if three-line titles look off).
- **Long category names:** the chip doesn't wrap. A 40-character name pushes the delete column. Cap the chip at `max-width: 220px` with `overflow: hidden; text-overflow: ellipsis`, and put the full name in `title`.
- **Many categories:** more than 8 run out of the 8 calendar colours, so colours repeat. The picker allows duplicates.
- **Week boundary:** `weekMinutes` uses `startOfWeek()` (Monday), the same as the Week page.

## Data: category colour

Categories don't have a colour yet. Add one:

- **SQL:** add a new idempotent file `supabase/tasks.sql`:
  `alter table categories add column if not exists color text check (color in ('slate','teal','sage','plum','clay','indigo','rose','stone'));`
- **Types:** add `color?: CalColor | null` to `Category` in `lib/types.ts`.
- **Helper:** `categoryColor(c, index)` in `lib/calendar.ts` returns `c.color ?? CAL_COLORS[index % CAL_COLORS.length]`, where `index` is the category's place in `activeCategories`. Use it everywhere a chip, dot or bar is drawn.
- **Store:** add `setCategoryColor(id, color)` in `lib/store.tsx` as `patch("categories", id, { color })`, following `setCategoryGoal`.
- **Seed:** give the demo seed (`lib/seed.ts`) a colour per category.
- **Picker:** in Manage, each category row gets a swatch picker built from `CAL_COLORS` / `CAL_COLOR_LABEL`. Reuse the swatch markup in `components/CalendarSettings.tsx`.

## Accessibility

- **Tab order:** quick add (title → category → priority → due → Add), then each row (checkbox → delete), then Completed earlier, then the rail (All tasks → categories → Manage). The rail sits after the list in the DOM, as on the canvas.
- **Date groups:** wrap each group in `<div role="group" aria-label="Due today">` (use the full `dueLabel` text), so the hidden repeated margins aren't the only date cue.
- **Labels:** the checkbox's `aria-label` is `Mark "{title}" done` / `Mark "{title}" not done`, plus `aria-pressed`. Delete's is `Delete "{title}"`. The quick-add title input gets a visually hidden `<label>`.
- **Rail:** rail items are `<button aria-pressed>`. Put the bar's numbers in the button's accessible name, e.g. "ZotMeet, 1 open, 3.5 of 5 hours this week".
- **Contrast:** 11px meta text uses `--color-neutral-700` (#605d5d, ≈ 5.8:1 on `--color-bg`), not `.text-muted`, which is about 3.6:1 and fails at that size.
- **Motion:** only the 120ms opacity fade on delete. Wrap it in `prefers-reduced-motion: no-preference`.

## Files

| File | Change |
| --- | --- |
| `app/(app)/tasks/page.tsx` | Rewrite the list and rail. Keep `CategoryEditor`/`CategoryRow` and move them into the Manage dialog. |
| `app/globals.css` | `.tl-row`, `.tl-head`, `.tl-date`, `.cat-chip`, `.cat-rail*`, the ≤700px rules. Then remove `.grid-cols` / `.group-head` / `.task-row` if nothing else uses them (grep first). |
| `lib/format.ts` | `byDueThenCategory`, `dueMargin`. |
| `lib/calendar.ts`, `lib/types.ts`, `lib/store.tsx`, `lib/seed.ts` | Category colour (see Data). |
| `supabase/tasks.sql` | The `color` column. |

## Check before calling it done

1. Run `npm run lint` and `npm run build`. Before touching routing or data fetching, read the relevant guide in `node_modules/next/dist/docs/` (see AGENTS.md).
2. In demo mode (no Supabase env), open `/tasks` with Playwright and compare it with artboard 1 at 1280px and at 390px:
   - Tick a task: it moves to Done today. Untick it: it returns to its date group.
   - Filter by a category: the margins and borders regroup, and the quick-add category follows the filter.
   - Manage: rename a category, change its colour and set its goal. The chip, dot and bar update.
3. Against Supabase, run `supabase/tasks.sql` and confirm that colours persist across a reload.
