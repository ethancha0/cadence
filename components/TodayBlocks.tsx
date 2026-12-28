"use client";

import Link from "next/link";
import { displayStatus, sameDay, timeRange } from "@/lib/day";
import { useNow, useStore } from "@/lib/store";

const STATUS = { planned: "Start", started: "Started", caught_up: "Logged", skipped: "Skipped", missed: "Missed" };

/** Today's blocks from Google Calendar, each with its start link. The Week page shows the ones planned in Cadence. */
export function TodayBlocks() {
  const { blockCalendar, planned, catName } = useStore();
  const now = useNow(true, 15_000);
  if (!blockCalendar) return null;
  const today = planned.filter((p) => sameDay(p.starts_at, new Date(now)));

  return (
    <section aria-label="Today's blocks" style={{ marginBottom: "var(--space-6)" }}>
      <div className="section-head">
        <h6>Today, from Google Calendar</h6>
        <a className="card-meta" href="https://calendar.google.com/calendar/r/day">
          Open calendar
        </a>
      </div>
      {today.map((p) => {
        const status = displayStatus(p, new Date(now));
        return (
          <div key={p.id} style={{ display: "flex", alignItems: "baseline", gap: "var(--space-3)", padding: "var(--space-2) 0", borderBottom: "1px solid var(--color-divider)" }}>
            <span className="text-muted small tnum" style={{ flex: "0 0 150px" }}>
              {timeRange(p.starts_at, p.ends_at)}
            </span>
            <span style={{ flex: 1, minWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
              {p.label || (p.category_id ? catName(p.category_id) : "Time block")}
            </span>
            {status === "planned" ? <Link href={`/session/start?planned=${p.id}`}>{STATUS.planned}</Link> : <span className="text-muted small">{STATUS[status]}</span>}
          </div>
        );
      })}
      {!today.length && (
        <p className="text-muted small" style={{ margin: 0 }}>
          Nothing on your timeblock calendar today.
        </p>
      )}
    </section>
  );
}
