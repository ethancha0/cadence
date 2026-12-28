// Which of a day's blocks a task belongs to, so "today" can ask about the tasks that have no time set aside.
// No npm: imports, so `node --test` can load it.
import type { PlannedSession } from "../../../lib/types.ts";

type Block = Pick<PlannedSession, "id" | "category_id" | "label" | "status" | "starts_at"> & { plan?: PlannedSession["plan"] };

const SMALL = new Set("a an and at by for from in into it my new of on or some the to up with".split(" "));
const wordsOf = (s: string) => [...new Set(s.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((w) => w && !SMALL.has(w)))];
/** Nearly the same word: "apps" and "app", or "testttt" and "test". */
const alike = (a: string, b: string) => a === b || (Math.min(a.length, b.length) >= 4 && (a.includes(b) || b.includes(a)));

/**
 * The block for a task. sure: it was assigned to the block, or one title has every word of the other. Not sure: the titles
 * share a word, or they're in the same category. null: nothing fits. Missed and skipped blocks don't count, as the task
 * still needs a time.
 */
export function blockFor<B extends Block>(task: { id: string; title: string; category_id: string }, blocks: B[]): { block: B; sure: boolean } | null {
  const open = blocks.filter((b) => b.status !== "missed" && b.status !== "skipped");
  const words = wordsOf(task.title);
  const scored = open.map((block) => {
    if (block.plan?.some((i) => i.task_id === task.id)) return { block, score: 4 };
    const title = wordsOf(block.label);
    const exact = title.filter((w) => words.includes(w)).length;
    if (exact && (exact === title.length || exact === words.length)) return { block, score: 3 };
    if (title.some((w) => words.some((x) => alike(w, x)))) return { block, score: 2 };
    return { block, score: block.category_id === task.category_id ? 1 : 0 };
  });
  const best = scored.reduce<(typeof scored)[number] | null>((a, s) => (s.score > (a?.score ?? 0) ? s : a), null);
  return best && { block: best.block, sure: best.score >= 3 };
}
