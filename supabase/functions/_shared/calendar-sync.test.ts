import assert from "node:assert/strict";
import test from "node:test";
import { eventCategory } from "./calendar-sync.ts";

const categories = ["UCI Classes", "Internship Recruiting", "Misc.", "LeetCode", "Bass", "Gym", "Money"].map((name) => ({ id: name, name }));
const earlier = new Map([["applications + cold emails", "Internship Recruiting"], ["old one", "archived"]]);
const of = (title: string) => eventCategory(title, categories, earlier);

test("an event's category: what that title was before, else the category named in it", () => {
  assert.equal(of("Applications + cold emails"), "Internship Recruiting");
  assert.equal(of("Bass practice"), "Bass");
  assert.equal(of("leetcode"), "LeetCode");
  assert.equal(of("UCI classes + second brain"), "UCI Classes");
  assert.equal(of("Request money owed"), "Money");
  assert.equal(of("misc: laundry"), "Misc.");
  assert.equal(of("Gym, then bass"), "Gym", "the first one named");
});

test("no category when the title names none, or only part of one", () => {
  for (const t of ["Dentist", "", "Bassoon lesson", "Classes", "old one"]) assert.equal(of(t), null, t);
});
