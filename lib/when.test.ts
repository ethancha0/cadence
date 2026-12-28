import assert from "node:assert/strict";
import test from "node:test";
import { type Command, dayBegins, type Hours, localDate, matchCategory, parseReply, parseWhen, type ReplyContext, sayClock, sayRange, localInstant, localStamp, sayDate, unclear } from "./when.ts";

const LA: Hours = { timezone: "America/Los_Angeles", dayStart: "08:00:00", windDown: "23:00:00" };
/** A Los Angeles wall-clock time. December is UTC-8. */
const la = (s: string, off = "-08:00") => new Date(`${s}:00${off}`);
const MON = la("2026-12-28T08:20");
const cats = [{ id: "b", name: "Bass" }, { id: "l", name: "LeetCode" }, { id: "g", name: "Gym and cooking" }, { id: "w", name: "Work apps" }];

const when = (s: string, now = MON, hours = LA) => {
  const r = parseWhen(s, now, hours);
  return r instanceof Date ? r.toISOString() : r;
};
const iso = (s: string, off?: string) => la(s, off).toISOString();
const say = (s: string, more: Partial<ReplyContext> = {}): Command => parseReply(s, { now: MON, hours: LA, categories: cats, ...more });

test("a time with AM or PM is the next one", () => {
  for (const s of ["4pm", "4 PM", "4:00pm", "4 p.m.", "at 4pm", "move to 4pm", "move it to 4pm", "16:00", "4p", "today 4pm", "4pm today", "tonight 4"]) {
    assert.equal(when(s), iso("2026-12-28T16:00"), s);
  }
  assert.equal(when("430pm"), iso("2026-12-28T16:30"));
  assert.equal(when("7am"), iso("2026-12-29T07:00"));
  assert.equal(when("noon"), iso("2026-12-28T12:00"));
  assert.equal(when("08:30"), iso("2026-12-28T08:30"));
});

test("a bare time is the next one inside the day's hours", () => {
  assert.equal(when("4"), iso("2026-12-28T16:00"));
  assert.equal(when("4:30"), iso("2026-12-28T16:30"));
  assert.equal(when("8:30"), iso("2026-12-28T08:30"));
  assert.equal(when("8:30", la("2026-12-28T08:31")), iso("2026-12-28T20:30"));
  assert.equal(when("4:30", la("2026-12-28T16:40")), iso("2026-12-29T16:30"));
  assert.equal(when("12"), iso("2026-12-28T12:00"));
  assert.equal(when("tomorrow 9"), iso("2026-12-29T09:00"));
  assert.equal(when("9 tomorrow"), iso("2026-12-29T09:00"));
  assert.equal(when("tomorrow at 2"), iso("2026-12-29T14:00"));
  // Neither 6 AM nor 6 PM is inside an 8-to-5 day: the next one.
  assert.equal(when("6", MON, { ...LA, windDown: "17:00" }), iso("2026-12-28T18:00"));
});

test("the current minute still counts", () => {
  assert.equal(when("4:30pm", new Date(la("2026-12-28T16:30").getTime() + 20_000)), iso("2026-12-28T16:30"));
});

test("weekdays, and a time today that's gone", () => {
  assert.equal(when("fri 2pm"), iso("2027-01-01T14:00"));
  assert.equal(when("Friday at 2"), iso("2027-01-01T14:00"));
  assert.equal(when("2pm on thursday"), iso("2026-12-31T14:00"));
  assert.equal(when("mon 9am"), iso("2026-12-28T09:00"));
  assert.equal(when("mon 8am"), iso("2027-01-04T08:00"));
  assert.equal(when("today 7am"), "past");
});

test("around midnight", () => {
  const late = la("2026-12-28T23:50");
  assert.equal(when("12:15am", late), iso("2026-12-29T00:15"));
  assert.equal(when("midnight", late), iso("2026-12-29T00:00"));
  assert.equal(when("tomorrow 9am", late), iso("2026-12-29T09:00"));
  assert.equal(when("tomorrow 9am", la("2026-12-29T00:10")), iso("2026-12-30T09:00"));
  assert.equal(when("9", late), iso("2026-12-29T09:00"));
  // A day that ends at 2 AM.
  assert.equal(when("12:30", late, { ...LA, dayStart: "10:00", windDown: "02:00" }), iso("2026-12-29T00:30"));
  // New Year's Eve.
  assert.equal(when("tomorrow 9am", la("2026-12-31T22:00")), iso("2027-01-01T09:00"));
});

test("daylight saving changes", () => {
  // Clocks go forward on Mar 14, 2027 at 2 AM, and back on Nov 7, 2027 at 2 AM.
  const before = la("2027-03-13T21:00");
  assert.equal(when("tomorrow 9am", before), iso("2027-03-14T09:00", "-07:00"));
  assert.equal(when("tomorrow 1:30am", before), iso("2027-03-14T01:30"));
  assert.equal(when("tomorrow 2:30am", before), iso("2027-03-14T03:30", "-07:00"), "2:30 doesn't exist that day");
  const fall = la("2027-11-06T21:00", "-07:00");
  assert.equal(when("tomorrow 9am", fall), iso("2027-11-07T09:00"));
  assert.equal(when("tomorrow 1:30am", fall), iso("2027-11-07T01:30", "-07:00"), "the first 1:30");
  assert.equal(when("1:30am", la("2027-11-07T01:45", "-07:00")), iso("2027-11-07T01:30"), "the second 1:30");
  assert.equal(dayBegins(LA.timezone, la("2027-03-14T12:00", "-07:00"), 1).toISOString(), iso("2027-03-15T00:00", "-07:00"));
  assert.equal(localDate(LA.timezone, fall, 1), "2027-11-07");
});

test("not a time", () => {
  for (const s of ["", "25", "4:75", "13pm", "0pm", "bass", "4-5pm", "4pmish", "tomorrow", "4 5", "in 4"]) assert.equal(when(s), null, s);
});

test("one-word replies", () => {
  for (const s of ["GO", "go!", " Go ", "start", "go now"]) assert.deepEqual(say(s), { do: "go" }, s);
  assert.deepEqual(say("go bass"), { do: "go", category: cats[0] });
  assert.deepEqual(say("DONE"), { do: "done" });
  assert.deepEqual(say("done 20"), { do: "done", minutes: 20 });
  assert.deepEqual(say("Same"), { do: "same" });
  assert.deepEqual(say("TODAY"), { do: "today" });
  assert.deepEqual(say("what do i have scheduled today"), { do: "today" });
  assert.deepEqual(say("Resume"), { do: "resume" });
  for (const s of ["", "?", "HELP", "hello there", "go away please", "done with this app", "drop everything", "4-5pm"]) assert.deepEqual(say(s), { do: "help" }, s);
});

test("a new time, or later", () => {
  assert.deepEqual(say("4pm"), { do: "move", at: la("2026-12-28T16:00") });
  assert.deepEqual(say("Tomorrow 9am."), { do: "move", at: la("2026-12-29T09:00") });
  assert.deepEqual(say("today 7am"), { do: "move", at: "past" });
  for (const s of ["+30", "+30m", "+ 30 min", "in 30 minutes"]) assert.deepEqual(say(s), { do: "later", minutes: 30 }, s);
  assert.deepEqual(say("+1h"), { do: "later", minutes: 60 });
  assert.deepEqual(say("+0"), { do: "help" });
});

test("SKIP, with a reason or a category", () => {
  assert.deepEqual(say("SKIP"), { do: "skip" });
  assert.deepEqual(say("skip it"), { do: "skip" });
  assert.deepEqual(say("SKIP too tired"), { do: "skip", reason: "too tired" });
  assert.deepEqual(say("Skip - Mom called"), { do: "skip", reason: "Mom called" });
  assert.deepEqual(say("skip because it's late"), { do: "skip", reason: "it's late" });
  assert.deepEqual(say("skip 3"), { do: "skip", reason: "Too tired" });
  assert.deepEqual(say("skip bass"), { do: "skip", category: cats[0], rest: "bass" });
  assert.deepEqual(say("skip bass, sore hand"), { do: "skip", category: cats[0], reason: "sore hand", rest: "bass, sore hand" });
  assert.deepEqual(say("skip work ran late"), { do: "skip", category: cats[3], reason: "ran late", rest: "work ran late" });
});

test("after SKIP asked why", () => {
  const ask = { asked: "reason" } as const;
  assert.deepEqual(say("1", ask), { do: "skip", reason: "Plans changed" });
  assert.deepEqual(say("3.", ask), { do: "skip", reason: "Too tired" });
  assert.deepEqual(say("Too much homework", ask), { do: "skip", reason: "Too much homework" });
  assert.deepEqual(say("meeting until 4", ask), { do: "skip", reason: "meeting until 4" });
  assert.deepEqual(say("GO", ask), { do: "go" });
  assert.deepEqual(say("4pm", ask), { do: "move", at: la("2026-12-28T16:00") });
});

test("minutes after a session ends", () => {
  assert.deepEqual(say("9", { asked: "minutes" }), { do: "minutes", minutes: 9 });
  assert.deepEqual(say("0", { asked: "minutes" }), { do: "minutes", minutes: 0 });
  assert.deepEqual(say("9"), { do: "move", at: la("2026-12-28T09:00") });
  assert.deepEqual(say("20"), { do: "minutes", minutes: 20 }, "20 can't be an hour");
  assert.deepEqual(say("20 min"), { do: "minutes", minutes: 20 });
  assert.deepEqual(say("1h 30m"), { do: "minutes", minutes: 90 });
  assert.deepEqual(say("bass 40 min"), { do: "minutes", minutes: 40, category: cats[0] });
});

test("planning a day", () => {
  const plan = (s: string) => {
    const r = say(s);
    return r.do === "plan" ? r.lines.map((l) => [l.category?.name ?? `?${l.name}`, l.at instanceof Date ? l.at.toISOString() : l.at]) : r.do;
  };
  const two = [["Bass", iso("2026-12-28T08:30")], ["LeetCode", iso("2026-12-28T14:00")]];
  for (const s of ["bass 8:30, leetcode 2", "Bass 8:30 and LeetCode 2", "bass at 8:30\nleetcode at 2pm", "8:30 bass, 2 leet code", "bass 8:30, and leetcode 2"]) {
    assert.deepEqual(plan(s), two, s);
  }
  assert.deepEqual(plan("bass tomorrow 9am"), [["Bass", iso("2026-12-29T09:00")]]);
  assert.deepEqual(plan("gym and cooking 5pm"), [["Gym and cooking", iso("2026-12-28T17:00")]]);
  assert.deepEqual(plan("guitar 9, bass 10"), [["?guitar", iso("2026-12-28T09:00")], ["Bass", iso("2026-12-28T10:00")]]);
  assert.deepEqual(plan("bass today 7am"), [["Bass", "past"]]);
  assert.equal(plan("i think i might be free at 4"), "help");
  assert.equal(plan("bass 8:30, something else"), "help");
});

test("SHORTER, DROP and PAUSE", () => {
  assert.deepEqual(say("SHORTER"), { do: "shorter" });
  assert.deepEqual(say("shorten bass"), { do: "shorter", category: cats[0] });
  for (const s of ["drop", "DROP it", "drop this week", "drop it this week"]) assert.deepEqual(say(s), { do: "drop" }, s);
  assert.deepEqual(say("drop leetcode this week"), { do: "drop", category: cats[1] });
  assert.deepEqual(say("PAUSE"), { do: "pause", days: 1 });
  assert.deepEqual(say("pause 5 days"), { do: "pause", days: 5 });
  assert.deepEqual(say("pause for a week"), { do: "pause", days: 7 });
  assert.deepEqual(say("pause 0"), { do: "help" });
});

test("reactions aren't replies", () => {
  for (const s of ["Loved “Bass now, until 9:30.”", 'Liked "Bass now"', "Reacted 👍 to “Bass now”"]) assert.deepEqual(say(s), { do: "ignore" }, s);
});

test("matchCategory: exact, then the start of just one", () => {
  assert.equal(matchCategory("leet code", cats)?.id, "l");
  assert.equal(matchCategory("work", cats)?.id, "w");
  assert.equal(matchCategory("ba", cats), undefined);
  assert.equal(matchCategory("bass", [...cats, { id: "x", name: "Bass covers" }])?.id, "b");
  assert.equal(matchCategory("bas", [...cats, { id: "x", name: "Bass covers" }]), undefined);
});

test("saying when, in plain characters", () => {
  const range = (a: string, b: string) => sayRange(LA.timezone, la(a), la(b), MON);
  assert.equal(range("2026-12-28T16:00", "2026-12-28T16:30"), "4:00-4:30 PM");
  assert.equal(range("2026-12-28T11:30", "2026-12-28T12:30"), "11:30 AM-12:30 PM");
  assert.equal(range("2026-12-29T09:00", "2026-12-29T10:00"), "tomorrow 9:00-10:00 AM");
  assert.equal(range("2027-01-01T09:00", "2027-01-01T10:00"), "Fri 9:00-10:00 AM");
  assert.equal(range("2027-01-08T09:00", "2027-01-08T10:00"), "Fri Jan 8 9:00-10:00 AM");
  assert.equal(sayClock(LA.timezone, la("2026-12-28T00:05")), "12:05 AM");
});

test("what the words can't carry goes to Claude", () => {
  for (const s of ["what's tomorrow look like?", "move bass to 5pm", "skip tomorrow's bass", "skip bass and move leetcode to 5", "skip everything today", "done with bass, start leetcode", "how much bass today", "what's on today and tomorrow", "pause until friday", "i was busy today, i'll do it tmr", "move lease track to friday", "push everything to monday", "finished the lease track", "all done with those", "do the resume one tomorrow", "yes", "tmr", "bass and leetcode tasks tmr"]) {
    assert.ok(unclear(say(s)), s);
  }
  for (const s of ["GO", "4pm", "skip too tired", "skip bass, sore hand", "SKIP", "bass 8:30, leetcode 2", "20", "TODAY", "what do i have scheduled today", "guitar 9, bass 10"]) {
    assert.ok(!unclear(say(s)), s);
  }
  assert.ok(unclear(say("what's tomorrow look like?", { asked: "reason" })), "a question isn't a reason to skip");
  assert.ok(!unclear(say("mom called", { asked: "reason" })));
});

test("local times and instants", () => {
  assert.equal(localInstant(LA.timezone, "2026-12-29T09:00")?.toISOString(), iso("2026-12-29T09:00"));
  for (const s of ["", "2026-12-29", "2026-13-29T09:00", "2026-12-29T09:00Z", "4pm"]) assert.equal(localInstant(LA.timezone, s), null, s);
  assert.equal(localStamp(LA.timezone, MON), "2026-12-28T08:20");
});

test("sayDate", () => {
  const say = (day: string) => sayDate(day, "2026-12-29"); // a Tuesday
  assert.deepEqual(["2026-12-29", "2026-12-30", "2027-01-01", "2027-01-04", "2027-01-05", "2027-02-10"].map(say), ["today", "tomorrow", "Friday", "Monday", "Jan 5", "Feb 10"]);
});
