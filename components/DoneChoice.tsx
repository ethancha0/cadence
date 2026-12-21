"use client";

import { X } from "lucide-react";

/**
 * Asked when a task in a Sheet-synced category is ticked: did you finish it (the Sheet row says Full) or do part of it
 * (Minimum)? Either way the task is marked done. Categories that don't sync tick straight away, with no question.
 */
export function DoneChoice({ goal, title, onPick, onCancel }: { goal: string; title: string; onPick: (full: boolean) => void; onCancel: () => void }) {
  return (
    <span
      className="done-choice"
      role="group"
      aria-label={`How much of "${title}" did you do?`}
      onKeyDown={(e) => e.key === "Escape" && onCancel()}
    >
      <span className="xsmall text-muted">Log to {goal}:</span>
      <button className="btn btn-secondary done-choice-btn" onClick={() => onPick(true)} title="Logs a Full session in the Sheet" autoFocus>
        Finished · Full
      </button>
      <button className="btn btn-secondary done-choice-btn" onClick={() => onPick(false)} title="Logs a Minimum session in the Sheet">
        Did part · Minimum
      </button>
      <button className="btn btn-ghost btn-icon done-choice-x" onClick={onCancel} aria-label="Cancel">
        <X size={12} />
      </button>
    </span>
  );
}
