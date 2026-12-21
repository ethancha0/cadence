"use client";

import { Calendar, Check, ChevronDown, Plus, X } from "lucide-react";
import { type CSSProperties, useMemo, useRef, useState } from "react";
import { ColorPick } from "@/components/CalendarSettings";
import { Capture } from "@/components/Capture";
import { DoneChoice } from "@/components/DoneChoice";
import { useNewTask } from "@/components/useNewTask";
import { categoryColor } from "@/lib/calendar";
import { byDueThenCategory, dueLabel, dueMargin, dueSoon, isoDate, PRIO_LABEL } from "@/lib/format";
import { useStore } from "@/lib/store";
import type { CalColor, Category, Priority, Task } from "@/lib/types";
import { hm } from "@/lib/week";

const PRIOS: Priority[] = ["high", "medium", "low"];

/** Inline custom properties that colour a .cat-chip (or a filled pill) with a calendar colour. */
const chipVars = (c: CalColor) => ({ "--bg": `var(--cal-${c}-bg)`, "--fg": `var(--cal-${c}-fg)` }) as CSSProperties;

/** "3.5 / 5 h" when both are whole half hours, else "1h 20m / 3h"; plus the spoken form for the rail button's name. */
function goalLabel(spent: number, goal: number): [string, string] {
  const s = Math.round(spent);
  if (s % 30 === 0 && goal % 30 === 0) return [`${s / 60} / ${goal / 60} h`, `${s / 60} of ${goal / 60} hours`];
  return [`${hm(s)} / ${hm(goal)}`, `${hm(s)} of ${hm(goal)}`];
}

/** What the date margin of a row shows: two lines, or one (Done today), or nothing (Completed earlier). */
interface Margin {
  label: string | null;
  sub: string;
  soon: boolean;
}

interface RowProps {
  task: Task;
  margin: Margin | null;
  /** Later rows of a date group keep the margin cell, hidden, so the columns stay aligned. */
  showMargin: boolean;
  last: boolean;
  cat: { name: string; color: CalColor; goal: string | null };
  onDone: (id: string, done: boolean, full?: boolean) => void;
  onDelete: (id: string) => void;
}

function TaskRow({ task: t, margin, showMargin, last, cat, onDone, onDelete }: RowProps) {
  const done = Boolean(t.done_at);
  // Ticking a task whose category syncs to the Sheet asks whether it was Full or Minimum first.
  const [asking, setAsking] = useState(false);
  const tick = () => (!done && cat.goal ? setAsking(true) : onDone(t.id, !done));
  return (
    <div className={`tl-row${last ? " last" : ""}${done ? " done" : ""}`}>
      <div className={`tl-date${margin?.soon ? " soon" : ""}`} style={showMargin ? undefined : { visibility: "hidden" }} aria-hidden="true">
        {margin?.label && <span className="tl-date-main">{margin.label}</span>}
        {margin && <span className="tl-date-sub">{margin.sub}</span>}
      </div>
      <button
        className={`check${done ? " on" : ""}`}
        onClick={tick}
        aria-label={done ? `Mark "${t.title}" not done` : `Mark "${t.title}" done`}
        aria-pressed={done}
        aria-expanded={cat.goal && !done ? asking : undefined}
      >
        {done && <Check size={12} strokeWidth={2.5} />}
      </button>
      <span className="tl-title">
        {t.title}
        {done && t.done_full != null && cat.goal && <span className="tl-level"> · {t.done_full ? "Full" : "Minimum"}</span>}
      </span>
      <span className="tl-cat">
        <span className="cat-chip" style={chipVars(cat.color)} title={cat.name}>
          {cat.name}
        </span>
        {t.priority === "high" && <span className="tag tag-accent">High</span>}
      </span>
      <button className="btn btn-ghost btn-icon tl-del" onClick={() => onDelete(t.id)} aria-label={`Delete "${t.title}"`}>
        <X size={14} />
      </button>
      {asking && cat.goal && (
        <div className="tl-choice">
          <DoneChoice
            goal={cat.goal}
            title={t.title}
            onPick={(full) => {
              setAsking(false);
              onDone(t.id, true, full);
            }}
            onCancel={() => setAsking(false)}
          />
        </div>
      )}
    </div>
  );
}

export default function TasksPage() {
  const { ready, data, categories, activeCategories, weekMinutes, setTaskDone, deleteTask } = useStore();
  const nt = useNewTask();
  const [filter, setFilter] = useState<string | null>(null);
  const manage = useRef<HTMLDialogElement>(null);
  const openManage = () => manage.current?.showModal();

  const view = useMemo(() => {
    const today = isoDate();
    const active = new Map(activeCategories.map((c, i) => [c.id, { c, color: categoryColor(c, i) }]));
    const positionOf = (id: string) => active.get(id)?.c.position ?? 0;
    const tasks = data.tasks.filter((t) => active.has(t.category_id));
    // A filter on a category that has since been archived falls back to all tasks.
    const f = filter && active.has(filter) ? filter : null;
    const shown = f ? tasks.filter((t) => t.category_id === f) : tasks;
    const byDoneDesc = (a: Task, b: Task) => b.done_at!.localeCompare(a.done_at!);

    const open = shown.filter((t) => !t.done_at).sort(byDueThenCategory(positionOf));
    const groups: { due: string | null; rows: Task[] }[] = [];
    for (const t of open) {
      const g = groups[groups.length - 1];
      if (g && g.due === t.due_date) g.rows.push(t);
      else groups.push({ due: t.due_date, rows: [t] });
    }
    const doneToday = shown.filter((t) => t.done_at && isoDate(new Date(t.done_at)) === today).sort(byDoneDesc);
    const doneEarlier = shown.filter((t) => t.done_at && isoDate(new Date(t.done_at)) !== today).sort(byDoneDesc);

    const openCount = new Map<string, number>();
    for (const t of tasks) if (!t.done_at) openCount.set(t.category_id, (openCount.get(t.category_id) ?? 0) + 1);
    const totalOpen = tasks.filter((t) => !t.done_at).length;

    return { filter: f, active, groups, doneToday, doneEarlier, openCount, totalOpen };
  }, [data.tasks, activeCategories, filter]);

  if (!ready) return <p className="text-muted">Loading…</p>;

  const filterCat = view.filter ? view.active.get(view.filter)?.c : undefined;

  const pick = (id: string | null) => {
    const next = id === view.filter ? null : id;
    setFilter(next);
    if (next) nt.setCategoryId(next);
  };
  const catOf = (t: Task) => {
    const a = view.active.get(t.category_id);
    return { name: a?.c.name ?? "Unknown category", color: a?.color ?? "stone", goal: a?.c.sheet_goal || null };
  };
  const rowProps = { onDone: setTaskDone, onDelete: deleteTask };
  const cidColor = view.active.get(nt.cid)?.color;

  return (
    <>
      <header className="page-header tight">
        <h1 className="page-title">Tasks</h1>
      </header>

      <div className="tasks-body">
        <div className="tl">
          <Capture />
          <div className="qa">
            <label htmlFor="nt-title" className="sr-only">
              New task
            </label>
            <input
              id="nt-title"
              className="input qa-title"
              value={nt.title}
              onChange={(e) => nt.setTitle(e.target.value)}
              onKeyDown={(e) => e.key === "Enter" && nt.submit()}
              placeholder="Add a task…"
            />
            <select
              className="qa-pill qa-cat"
              value={nt.cid}
              onChange={(e) => nt.setCategoryId(e.target.value)}
              aria-label="Category"
              disabled={!nt.categories.length}
              style={cidColor ? chipVars(cidColor) : undefined}
            >
              {nt.categories.map((c) => (
                <option key={c.id} value={c.id}>
                  {c.name}
                </option>
              ))}
            </select>
            <select className="qa-pill" value={nt.priority} onChange={(e) => nt.setPriority(e.target.value as Priority)} aria-label="Priority">
              {PRIOS.map((p) => (
                <option key={p} value={p}>
                  {PRIO_LABEL[p]}
                </option>
              ))}
            </select>
            <label className="qa-pill">
              <Calendar size={14} aria-hidden="true" />
              <input type="date" min={isoDate()} value={nt.due} onChange={(e) => nt.setDue(e.target.value)} aria-label="Due date" />
            </label>
            <button className="btn btn-primary" onClick={nt.submit} disabled={!nt.canAdd}>
              <Plus size={14} />
              Add
            </button>
          </div>
          {!nt.categories.length && (
            <p className="small qa-hint">
              Add a category first.{" "}
              <button className="link-btn" onClick={openManage}>
                Manage categories
              </button>
            </p>
          )}

          <div className="tl-head" aria-hidden="true">
            <span>Due</span>
            <span />
            <span>Task</span>
            <span className="tl-head-cat">Category</span>
            <span />
          </div>

          {view.groups.map((g) => {
            const [label, sub] = dueMargin(g.due);
            const margin = { label, sub, soon: g.due != null && dueSoon(g.due) };
            return (
              <div key={g.due ?? "none"} role="group" aria-label={dueLabel(g.due)}>
                {g.rows.map((t, i) => (
                  <TaskRow key={t.id} task={t} margin={margin} showMargin={i === 0} last={i === g.rows.length - 1} cat={catOf(t)} {...rowProps} />
                ))}
              </div>
            );
          })}
          {!view.groups.length && <p className="empty-line">{filterCat ? `Nothing open in ${filterCat.name}.` : "Nothing open. Add a task above."}</p>}

          {view.doneToday.length > 0 && (
            <div role="group" aria-label="Done today">
              {view.doneToday.map((t, i) => (
                <TaskRow
                  key={t.id}
                  task={t}
                  margin={{ label: null, sub: "Done today", soon: false }}
                  showMargin={i === 0}
                  last={i === view.doneToday.length - 1}
                  cat={catOf(t)}
                  {...rowProps}
                />
              ))}
            </div>
          )}

          {view.doneEarlier.length > 0 && (
            <details className="task-dropdown">
              <summary>
                <span className="task-dropdown-label">
                  <ChevronDown size={14} />
                  Completed earlier
                </span>
                <span className="card-meta tnum">{view.doneEarlier.length}</span>
              </summary>
              {view.doneEarlier.map((t, i) => (
                <TaskRow key={t.id} task={t} margin={null} showMargin={false} last={i === view.doneEarlier.length - 1} cat={catOf(t)} {...rowProps} />
              ))}
            </details>
          )}
        </div>

        <aside className="cat-rail" aria-label="Categories">
          <div className="cat-rail-head">
            <h6>Categories</h6>
            <button className="btn btn-secondary" onClick={openManage}>
              Manage
            </button>
          </div>
          <div className="cat-rail-list">
            <button className="cat-rail-item" aria-pressed={!view.filter} onClick={() => pick(null)} aria-label={`All tasks, ${view.totalOpen} open`}>
              <span />
              <span>All tasks</span>
              <span className="cat-rail-count tnum">{view.totalOpen}</span>
            </button>
            {activeCategories.map((c, i) => {
              const color = categoryColor(c, i);
              const open = view.openCount.get(c.id) ?? 0;
              const goal = c.weekly_goal_minutes ?? 0;
              const spent = weekMinutes(c.id);
              const [shown, spoken] = goalLabel(spent, goal);
              return (
                <button
                  key={c.id}
                  className="cat-rail-item"
                  aria-pressed={view.filter === c.id}
                  onClick={() => pick(c.id)}
                  aria-label={`${c.name}, ${open} open${goal ? `, ${spoken} this week` : ""}`}
                  style={{ "--sw": `var(--cal-${color}-sw)` } as CSSProperties}
                >
                  <span className="cat-rail-dot" />
                  <span className="cat-rail-name">{c.name}</span>
                  <span className="cat-rail-count tnum">{open} open</span>
                  {goal > 0 && (
                    <span className="cat-rail-goal">
                      <span className="cat-rail-bar">
                        <span style={{ width: `${Math.min(100, (spent / goal) * 100)}%` }} />
                      </span>
                      <span className="cat-rail-count tnum">{shown}</span>
                    </span>
                  )}
                </button>
              );
            })}
          </div>
          <p className="cat-rail-note">Bars: hours logged this week against each category&apos;s weekly goal. Click a category to filter the list.</p>
        </aside>
      </div>

      <dialog ref={manage} className="manage-dialog" aria-labelledby="manage-title">
        <div className="manage-head">
          <h2 id="manage-title">Categories</h2>
          <button className="btn btn-ghost btn-icon" onClick={() => manage.current?.close()} aria-label="Close">
            <X size={16} />
          </button>
        </div>
        <CategoryEditor categories={categories} activeCategories={activeCategories} />
      </dialog>
    </>
  );
}

function CategoryEditor({ categories, activeCategories }: { categories: Category[]; activeCategories: Category[] }) {
  const { addCategory } = useStore();
  const [name, setName] = useState("");
  const taken = (n: string, except?: string) => categories.some((c) => c.id !== except && c.name.toLowerCase() === n.trim().toLowerCase());
  const canAdd = Boolean(name.trim()) && !taken(name);
  const submit = () => {
    if (!canAdd) return;
    addCategory(name.trim());
    setName("");
  };
  const colorOf = (c: Category) => {
    const i = activeCategories.indexOf(c);
    return categoryColor(c, i >= 0 ? i : categories.indexOf(c));
  };

  return (
    <section>
      <p className="text-muted xsmall" style={{ marginBottom: "var(--space-2)" }}>
        Every task belongs to a category. Your pros and deltas are filed under that category, so they come back whenever you pick a task from it. Rename in
        place. The weekly goal is the time budget the Week page fills toward. Archiving hides a category and its tasks but keeps its notes and history.
      </p>
      {categories.map((c) => (
        <CategoryRow key={c.id} c={c} color={colorOf(c)} taken={(n) => taken(n, c.id)} />
      ))}
      <div className="cat-row">
        <input
          className="input"
          value={name}
          onChange={(e) => setName(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && submit()}
          placeholder="New category…"
          aria-label="New category"
        />
        <button className="btn btn-primary" onClick={submit} disabled={!canAdd}>
          Add
        </button>
      </div>
      {name.trim() && taken(name) && <p className="xsmall" style={{ color: "var(--color-accent-700)" }}>That category already exists.</p>}
    </section>
  );
}

function CategoryRow({ c, color, taken }: { c: Category; color: CalColor; taken: (n: string) => boolean }) {
  const { renameCategory, setCategoryArchived, setCategoryGoal, setCategoryColor } = useStore();
  const [name, setName] = useState(c.name);
  const [goal, setGoal] = useState(c.weekly_goal_minutes ? String(c.weekly_goal_minutes / 60) : "");
  const commitGoal = () => {
    const h = parseFloat(goal);
    const minutes = isNaN(h) || h <= 0 ? null : Math.round(h * 4) * 15;
    setGoal(minutes ? String(minutes / 60) : "");
    if (minutes !== (c.weekly_goal_minutes ?? null)) setCategoryGoal(c.id, minutes);
  };
  const commit = () => {
    const n = name.trim();
    if (!n || n === c.name || taken(n)) return setName(c.name);
    renameCategory(c.id, n);
  };
  return (
    <div className="cat-row" style={{ opacity: c.archived ? 0.55 : 1, gridTemplateColumns: "minmax(0, 1fr) auto auto" }}>
      <input
        className="input"
        value={name}
        onChange={(e) => setName(e.target.value)}
        onBlur={commit}
        onKeyDown={(e) => e.key === "Enter" && (e.target as HTMLInputElement).blur()}
        aria-label={`Rename ${c.name}`}
      />
      <label style={{ display: "flex", alignItems: "center", gap: 6 }} className="xsmall">
        <input
          className="input tnum"
          type="number"
          min={0}
          step={0.5}
          value={goal}
          placeholder="—"
          onChange={(e) => setGoal(e.target.value)}
          onBlur={commitGoal}
          onKeyDown={(e) => e.key === "Enter" && (e.target as HTMLInputElement).blur()}
          aria-label={`Weekly goal for ${c.name}, in hours`}
          style={{ width: 72 }}
          disabled={c.archived}
        />
        h / week
      </label>
      <button className="btn btn-secondary" onClick={() => setCategoryArchived(c.id, !c.archived)}>
        {c.archived ? "Restore" : "Archive"}
      </button>
      {!c.archived && (
        <div style={{ gridColumn: "1 / -1" }} aria-label={`Colour for ${c.name}`} role="group">
          <ColorPick name={`cat-color-${c.id}`} value={color} onChange={(col) => setCategoryColor(c.id, col)} />
        </div>
      )}
    </div>
  );
}
