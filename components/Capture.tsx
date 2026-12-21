"use client";

import { Calendar, Check, CheckSquare, Mic, Play, Sparkles, Square, Trash2, X } from "lucide-react";
import Link from "next/link";
import { useCallback, useEffect, useRef, useState } from "react";
import { type CaptureRequest, type CaptureResponse, localStamp, MAX_TEXT, MEMO_DAYS, type Suggestion, whenLabel } from "@/lib/capture";
import { PRIO_LABEL } from "@/lib/format";
import { useStore } from "@/lib/store";
import { createClient } from "@/lib/supabase/client";
import type { Priority } from "@/lib/types";

// Quick capture on the Tasks page: type or say anything, and Claude suggests tasks and calendar events.
// Each suggestion is a card the user can edit, then Add or dismiss. Nothing is written until they click Add.

type Card = Suggestion & { key: string; state: "open" | "saving" | "saved"; error?: string; link?: string | null };
type EventCard = Extract<Card, { kind: "event" }>;
type TaskCard = Extract<Card, { kind: "task" }>;

interface Memo {
  id: string;
  path: string;
  mime: string;
  seconds: number;
  transcript: string;
  created_at: string;
}

/** The parts of the Web Speech API used here (not in TypeScript's DOM types). */
interface Recognition {
  continuous: boolean;
  interimResults: boolean;
  lang: string;
  onresult: ((e: { resultIndex: number; results: ArrayLike<{ isFinal: boolean; 0: { transcript: string } }> }) => void) | null;
  onend: (() => void) | null;
  onerror: ((e: { error: string }) => void) | null;
  start(): void;
  stop(): void;
}
type RecognitionCtor = new () => Recognition;

const MAX_SECONDS = 5 * 60;
const PRIOS: Priority[] = ["high", "medium", "low"];
const key = () => Math.random().toString(36).slice(2);

function speechCtor(): RecognitionCtor | null {
  if (typeof window === "undefined") return null;
  const w = window as unknown as { SpeechRecognition?: RecognitionCtor; webkitSpeechRecognition?: RecognitionCtor };
  return w.SpeechRecognition ?? w.webkitSpeechRecognition ?? null;
}

function recorderType(): string {
  for (const t of ["audio/webm;codecs=opus", "audio/webm", "audio/mp4", "audio/ogg"]) if (MediaRecorder.isTypeSupported(t)) return t;
  return "";
}

/** Missing table or bucket: capture.sql hasn't been run. */
const notSetUp = (e: { code?: string; message?: string } | null) =>
  Boolean(e && (e.code === "42P01" || e.code === "PGRST205" || /bucket not found/i.test(e.message ?? "")));

export function Capture() {
  const { mode, activeCategories, addTask } = useStore();
  const [text, setText] = useState("");
  const [busy, setBusy] = useState(false);
  const [cards, setCards] = useState<Card[]>([]);
  const [problem, setProblem] = useState<string | null>(null);
  const [empty, setEmpty] = useState(false);
  const [google, setGoogle] = useState<"unknown" | "connected" | "off">("unknown");

  // ---------- suggestions ----------

  const suggest = useCallback(
    async (raw: string, source: "text" | "voice") => {
      const note = raw.trim();
      if (!note) return;
      setBusy(true);
      setProblem(null);
      setEmpty(false);
      try {
        const res = await fetch("/api/capture", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            text: note.slice(0, MAX_TEXT),
            now: localStamp(),
            tz: Intl.DateTimeFormat().resolvedOptions().timeZone,
            categories: activeCategories.map((c) => ({ id: c.id, name: c.name })),
            source,
          } satisfies CaptureRequest),
        });
        const body = (await res.json().catch(() => ({ error: `The server answered ${res.status}.` }))) as CaptureResponse;
        if ("error" in body) return setProblem(body.error);
        if (!body.suggestions.length) return setEmpty(true);
        setCards((c) => [...body.suggestions.map((s) => ({ ...s, key: key(), state: "open" as const })), ...c.filter((x) => x.state !== "saved")]);
        setText("");
      } catch {
        setProblem("Couldn't reach Cadence's server. Check your connection and try again.");
      } finally {
        setBusy(false);
      }
    },
    [activeCategories],
  );

  const edit = (k: string, p: Partial<TaskCard> | Partial<EventCard>) => setCards((cs) => cs.map((c) => (c.key === k ? ({ ...c, error: undefined, ...p } as Card) : c)));
  const dismiss = (k: string) => setCards((cs) => cs.filter((c) => c.key !== k));
  const asTask = (c: EventCard) =>
    setCards((cs) =>
      cs.map((x) =>
        x.key === c.key ? { kind: "task", key: c.key, state: "open", title: c.title, category_id: null, priority: "medium", due_date: c.start.slice(0, 10) } : x,
      ),
    );

  const add = async (c: Card) => {
    if (c.kind === "task") {
      if (!c.category_id) return edit(c.key, { error: "Pick a category first." } as Partial<TaskCard>);
      addTask({ title: c.title.trim(), category_id: c.category_id, priority: c.priority, due_date: c.due_date });
      setCards((cs) => cs.map((x) => (x.key === c.key ? { ...x, state: "saved" } : x)));
      return;
    }
    setCards((cs) => cs.map((x) => (x.key === c.key ? { ...x, state: "saving", error: undefined } : x)));
    try {
      const res = await fetch("/api/google/events", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ title: c.title, start: c.start, end: c.end, all_day: c.all_day, location: c.location, tz: Intl.DateTimeFormat().resolvedOptions().timeZone }),
      });
      const body = (await res.json().catch(() => ({}))) as { ok?: boolean; link?: string | null; error?: string };
      setCards((cs) =>
        cs.map((x) =>
          x.key === c.key ? (body.ok ? { ...x, state: "saved", link: body.link } : { ...x, state: "open", error: body.error ?? `Google answered ${res.status}.` }) : x,
        ),
      );
    } catch {
      setCards((cs) => cs.map((x) => (x.key === c.key ? { ...x, state: "open", error: "Couldn't reach Cadence's server." } : x)));
    }
  };

  const ready = (c: Card) => c.state === "open" && c.title.trim() && (c.kind === "task" ? Boolean(c.category_id) : google === "connected");
  const open = cards.filter((c) => c.state !== "saved");
  const addAll = () => open.filter(ready).forEach((c) => void add(c));

  // Whether events can go to Google Calendar: needs Supabase and a connected account.
  useEffect(() => {
    if (mode !== "supabase") return;
    let live = true;
    fetch("/api/google")
      .then((r) => r.json())
      .then((s: { configured?: boolean; email?: string | null }) => live && setGoogle(s.configured && s.email ? "connected" : "off"))
      .catch(() => live && setGoogle("off"));
    return () => {
      live = false;
    };
  }, [mode]);

  // ---------- voice ----------

  const [rec, setRec] = useState<{ seconds: number } | null>(null);
  const [voiceNote, setVoiceNote] = useState<string | null>(null);
  const recorder = useRef<MediaRecorder | null>(null);
  const recognition = useRef<Recognition | null>(null);
  const heard = useRef({ final: "", interim: "" });
  const recording = useRef(false);
  const startedAt = useRef(0);
  const tick = useRef<ReturnType<typeof setInterval> | null>(null);

  const memos = useMemos(mode === "supabase");

  const stop = useCallback(() => {
    if (!recording.current) return;
    recording.current = false;
    if (tick.current) clearInterval(tick.current);
    recognition.current?.stop();
    recorder.current?.stop();
    setRec(null);
  }, []);

  const start = async () => {
    setProblem(null);
    setVoiceNote(null);
    if (!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === "undefined") return setProblem("This browser can't record audio.");
    let stream: MediaStream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    } catch {
      return setProblem("Cadence needs your microphone for voice memos. Allow it in your browser's site settings, then try again.");
    }
    const type = recorderType();
    const mr = new MediaRecorder(stream, type ? { mimeType: type } : undefined);
    const chunks: Blob[] = [];
    mr.ondataavailable = (e) => e.data.size && chunks.push(e.data);
    mr.onstop = () => {
      stream.getTracks().forEach((t) => t.stop());
      const seconds = Math.round((Date.now() - startedAt.current) / 1000);
      const blob = new Blob(chunks, { type: mr.mimeType || type || "audio/webm" });
      // The recognizer delivers its last words just after it stops.
      setTimeout(() => {
        const transcript = `${heard.current.final} ${heard.current.interim}`.replace(/\s+/g, " ").trim();
        setText(transcript);
        if (mode === "supabase") void memos.save(blob, seconds, transcript).then((msg) => msg && setVoiceNote(msg));
        else setVoiceNote("In demo mode the recording isn't kept.");
        if (transcript) void suggest(transcript, "voice");
        else if (!speechCtor()) setVoiceNote("This browser can't turn speech into text, so type what you said. Chrome and Safari can.");
        else setProblem("Didn't catch any words. Try again a little closer to the microphone.");
      }, 400);
    };

    heard.current = { final: "", interim: "" };
    const Ctor = speechCtor();
    if (Ctor) {
      const r = new Ctor();
      r.continuous = true;
      r.interimResults = true;
      r.lang = navigator.language || "en-US";
      r.onresult = (e) => {
        let interim = "";
        for (let i = e.resultIndex; i < e.results.length; i++) {
          const res = e.results[i];
          if (res.isFinal) heard.current.final += ` ${res[0].transcript}`;
          else interim += res[0].transcript;
        }
        heard.current.interim = interim;
        setText(`${heard.current.final} ${interim}`.replace(/\s+/g, " ").trim());
      };
      // Browsers end recognition after a pause; carry on while still recording.
      r.onend = () => {
        if (recording.current) {
          heard.current.final += ` ${heard.current.interim}`;
          heard.current.interim = "";
          try {
            r.start();
          } catch {
            /* already restarting */
          }
        }
      };
      r.onerror = (e) => {
        if (e.error === "not-allowed") setVoiceNote("Speech recognition was blocked, so only the recording is kept. Type what you said.");
      };
      recognition.current = r;
      try {
        r.start();
      } catch {
        /* recording still works without it */
      }
    } else {
      recognition.current = null;
    }

    recorder.current = mr;
    mr.start(1000);
    recording.current = true;
    startedAt.current = Date.now();
    setText("");
    setRec({ seconds: 0 });
    tick.current = setInterval(() => {
      const s = Math.round((Date.now() - startedAt.current) / 1000);
      setRec({ seconds: s });
      if (s >= MAX_SECONDS) stop();
    }, 500);
  };

  // Stop the microphone when leaving the page mid-recording.
  useEffect(() => () => stop(), [stop]);

  const clock = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;

  return (
    <section className="cap" aria-label="Quick capture">
      <div className={`cap-box${rec ? " rec" : ""}`}>
        <Sparkles size={16} className="cap-spark" aria-hidden="true" />
        <label htmlFor="cap-text" className="sr-only">
          Type or say anything
        </label>
        <textarea
          id="cap-text"
          className="cap-text"
          rows={text.length > 90 ? 3 : 1}
          value={text}
          maxLength={MAX_TEXT}
          readOnly={Boolean(rec)}
          onChange={(e) => setText(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.shiftKey) {
              e.preventDefault();
              void suggest(text, "text");
            }
          }}
          placeholder={rec ? "Listening…" : "Type or say anything, like \u201cdinner with Julia 7pm Thursday\u201d"}
        />
        {rec ? (
          <button className="btn btn-primary cap-mic on" onClick={stop} aria-label="Stop recording">
            <Square size={12} fill="currentColor" />
            <span className="tnum">{clock(rec.seconds)}</span>
          </button>
        ) : (
          <button className="btn btn-ghost btn-icon cap-mic" onClick={() => void start()} disabled={busy} aria-label="Record a voice memo" title="Record a voice memo">
            <Mic size={16} />
          </button>
        )}
        <button className="btn btn-primary" onClick={() => void suggest(text, "text")} disabled={busy || Boolean(rec) || !text.trim()}>
          {busy ? "Reading…" : "Suggest"}
        </button>
      </div>
      {problem && <p className="xsmall cap-msg err">{problem}</p>}
      {voiceNote && <p className="xsmall cap-msg text-muted">{voiceNote}</p>}
      {empty && <p className="xsmall cap-msg text-muted">Nothing in that looked like a task or an event.</p>}

      {open.length > 0 && (
        <div className="cap-cards">
          <div className="cap-cards-head">
            <span className="xsmall text-muted">Check these before adding. Nothing is saved until you click Add.</span>
            {open.filter(ready).length > 1 && (
              <button className="btn btn-secondary" onClick={addAll}>
                Add all {open.filter(ready).length}
              </button>
            )}
          </div>
          {open.map((c) =>
            c.kind === "task" ? (
              <TaskSuggestion key={c.key} c={c} cats={activeCategories} onEdit={(p) => edit(c.key, p)} onAdd={() => void add(c)} onDismiss={() => dismiss(c.key)} />
            ) : (
              <EventSuggestion
                key={c.key}
                c={c}
                google={mode === "supabase" ? google : "off"}
                onEdit={(p) => edit(c.key, p)}
                onAdd={() => void add(c)}
                onTask={() => asTask(c)}
                onDismiss={() => dismiss(c.key)}
              />
            ),
          )}
        </div>
      )}
      {cards
        .filter((c) => c.state === "saved")
        .slice(0, 3)
        .map((c) => (
          <p key={c.key} className="xsmall cap-done">
            <Check size={12} aria-hidden="true" /> {c.kind === "task" ? "Added task" : "Added to Google Calendar"}: {c.title}
            {c.kind === "event" && c.link && (
              <>
                {" "}
                · <a href={c.link} target="_blank" rel="noreferrer">Open</a>
              </>
            )}
            <button className="link-btn cap-done-x" onClick={() => dismiss(c.key)} aria-label="Hide">
              <X size={12} />
            </button>
          </p>
        ))}

      {memos.list.length > 0 && (
        <details className="task-dropdown cap-memos">
          <summary>
            <span className="task-dropdown-label">
              <Mic size={14} />
              Voice memos
            </span>
            <span className="card-meta">kept {MEMO_DAYS} days · {memos.list.length}</span>
          </summary>
          {memos.list.map((m) => (
            <MemoRow key={m.id} m={m} url={memos.url} onDelete={() => void memos.remove(m)} onReuse={() => setText(m.transcript)} />
          ))}
        </details>
      )}
    </section>
  );
}

function TaskSuggestion({
  c,
  cats,
  onEdit,
  onAdd,
  onDismiss,
}: {
  c: TaskCard;
  cats: { id: string; name: string }[];
  onEdit: (p: Partial<TaskCard>) => void;
  onAdd: () => void;
  onDismiss: () => void;
}) {
  return (
    <div className="cap-card">
      <span className="cap-kind">
        <CheckSquare size={13} aria-hidden="true" /> Task
      </span>
      <input className="input cap-title" value={c.title} onChange={(e) => onEdit({ title: e.target.value })} aria-label="Task title" />
      <div className="cap-fields">
        <select className="qa-pill" value={c.category_id ?? ""} onChange={(e) => onEdit({ category_id: e.target.value || null })} aria-label="Category">
          <option value="">Pick a category…</option>
          {cats.map((x) => (
            <option key={x.id} value={x.id}>
              {x.name}
            </option>
          ))}
        </select>
        <select className="qa-pill" value={c.priority} onChange={(e) => onEdit({ priority: e.target.value as Priority })} aria-label="Priority">
          {PRIOS.map((p) => (
            <option key={p} value={p}>
              {PRIO_LABEL[p]}
            </option>
          ))}
        </select>
        <label className="qa-pill">
          <Calendar size={14} aria-hidden="true" />
          <input type="date" value={c.due_date ?? ""} onChange={(e) => onEdit({ due_date: e.target.value || null })} aria-label="Due date" />
        </label>
      </div>
      <div className="cap-actions">
        <button className="btn btn-primary" onClick={onAdd} disabled={!c.title.trim()}>
          Add task
        </button>
        <button className="btn btn-ghost btn-icon" onClick={onDismiss} aria-label={`Dismiss "${c.title}"`}>
          <X size={14} />
        </button>
      </div>
      {c.error && <p className="xsmall cap-msg err cap-card-err">{c.error}</p>}
    </div>
  );
}

function EventSuggestion({
  c,
  google,
  onEdit,
  onAdd,
  onTask,
  onDismiss,
}: {
  c: EventCard;
  google: "unknown" | "connected" | "off";
  onEdit: (p: Partial<EventCard>) => void;
  onAdd: () => void;
  onTask: () => void;
  onDismiss: () => void;
}) {
  const type = c.all_day ? "date" : "datetime-local";
  return (
    <div className="cap-card">
      <span className="cap-kind event">
        <Calendar size={13} aria-hidden="true" /> Event
      </span>
      <input className="input cap-title" value={c.title} onChange={(e) => onEdit({ title: e.target.value })} aria-label="Event title" />
      <div className="cap-fields">
        <span className="small cap-when">{whenLabel(c)}</span>
        <details className="cap-edit">
          <summary className="xsmall">Change time</summary>
          <div className="cap-fields">
            <label className="qa-pill">
              Starts
              <input type={type} value={c.start} onChange={(e) => e.target.value && onEdit({ start: e.target.value })} />
            </label>
            <label className="qa-pill">
              Ends
              <input type={type} value={c.end} min={c.start} onChange={(e) => e.target.value && onEdit({ end: e.target.value })} />
            </label>
            <label className="qa-pill">
              <input
                type="checkbox"
                checked={c.all_day}
                onChange={(e) =>
                  onEdit(
                    e.target.checked
                      ? { all_day: true, start: c.start.slice(0, 10), end: c.end.slice(0, 10) }
                      : { all_day: false, start: `${c.start.slice(0, 10)}T09:00`, end: `${c.end.slice(0, 10)}T10:00` },
                  )
                }
              />
              All day
            </label>
          </div>
        </details>
        {c.location && <span className="xsmall text-muted">{c.location}</span>}
      </div>
      <div className="cap-actions">
        {google === "connected" ? (
          <button className="btn btn-primary" onClick={onAdd} disabled={c.state === "saving" || !c.title.trim() || c.end < c.start}>
            {c.state === "saving" ? "Adding…" : "Add to calendar"}
          </button>
        ) : (
          <button className="btn btn-secondary" onClick={onTask}>
            Make it a task
          </button>
        )}
        <button className="btn btn-ghost btn-icon" onClick={onDismiss} aria-label={`Dismiss "${c.title}"`}>
          <X size={14} />
        </button>
      </div>
      {google === "off" && (
        <p className="xsmall text-muted cap-card-err">
          To add events, <Link href="/settings">connect Google Calendar in Settings</Link>.
        </p>
      )}
      {c.error && <p className="xsmall cap-msg err cap-card-err">{c.error}</p>}
    </div>
  );
}

function MemoRow({ m, url, onDelete, onReuse }: { m: Memo; url: (m: Memo) => Promise<string | null>; onDelete: () => void; onReuse: () => void }) {
  const [src, setSrc] = useState<string | null>(null);
  const when = new Date(m.created_at).toLocaleString(undefined, { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  return (
    <div className="cap-memo">
      <div className="cap-memo-head">
        <span className="small">{when}</span>
        <span className="xsmall text-muted tnum">{Math.floor(m.seconds / 60)}:{String(m.seconds % 60).padStart(2, "0")}</span>
        <span className="cap-memo-actions">
          {!src && (
            <button className="btn btn-ghost btn-icon" onClick={() => void url(m).then(setSrc)} aria-label="Play">
              <Play size={14} />
            </button>
          )}
          {m.transcript && (
            <button className="link-btn xsmall" onClick={onReuse}>
              Suggest again
            </button>
          )}
          <button className="btn btn-ghost btn-icon" onClick={onDelete} aria-label="Delete memo">
            <Trash2 size={14} />
          </button>
        </span>
      </div>
      {src && <audio controls autoPlay src={src} className="cap-audio" />}
      <p className="xsmall text-muted cap-memo-text">{m.transcript || "No transcript."}</p>
    </div>
  );
}

/** The signed-in user's recordings from the last MEMO_DAYS days; older ones are deleted when this loads. */
function useMemos(enabled: boolean) {
  const [list, setList] = useState<Memo[]>([]);

  const load = useCallback(async () => {
    const sb = createClient();
    const cutoff = new Date(Date.now() - MEMO_DAYS * 864e5).toISOString();
    const { data: old } = await sb.from("memos").select("id, path").lt("created_at", cutoff);
    if (old?.length) {
      await sb.storage.from("memos").remove(old.map((o) => o.path));
      await sb.from("memos").delete().in("id", old.map((o) => o.id));
    }
    const { data, error } = await sb.from("memos").select("*").gte("created_at", cutoff).order("created_at", { ascending: false });
    if (!error) setList((data ?? []) as Memo[]);
  }, []);

  useEffect(() => {
    if (!enabled) return;
    const t = setTimeout(() => void load(), 0);
    return () => clearTimeout(t);
  }, [enabled, load]);

  /** Uploads a recording and files it. Returns a message for the user when it couldn't be kept. */
  const save = useCallback(
    async (blob: Blob, seconds: number, transcript: string): Promise<string | null> => {
      if (!blob.size) return null;
      const sb = createClient();
      const { data: auth } = await sb.auth.getUser();
      if (!auth.user) return "Signed out, so the recording wasn't kept.";
      const id = crypto.randomUUID();
      const mime = blob.type.split(";")[0] || "audio/webm";
      const path = `${auth.user.id}/${id}.${mime.includes("mp4") ? "m4a" : mime.includes("ogg") ? "ogg" : "webm"}`;
      const up = await sb.storage.from("memos").upload(path, blob, { contentType: mime });
      if (up.error) return notSetUp(up.error) ? "Recordings aren't kept yet: run supabase/capture.sql (see the README)." : `The recording wasn't kept: ${up.error.message}`;
      const { error } = await sb.from("memos").insert({ id, path, mime, seconds, transcript });
      if (error) {
        await sb.storage.from("memos").remove([path]);
        return notSetUp(error) ? "Recordings aren't kept yet: run supabase/capture.sql (see the README)." : `The recording wasn't kept: ${error.message}`;
      }
      await load();
      return null;
    },
    [load],
  );

  const remove = useCallback(
    async (m: Memo) => {
      const sb = createClient();
      await sb.storage.from("memos").remove([m.path]);
      await sb.from("memos").delete().eq("id", m.id);
      await load();
    },
    [load],
  );

  const url = useCallback(async (m: Memo) => {
    const { data } = await createClient().storage.from("memos").createSignedUrl(m.path, 3600);
    return data?.signedUrl ?? null;
  }, []);

  return { list: enabled ? list : [], save, remove, url };
}
