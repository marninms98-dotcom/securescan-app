// node --test tools/report/build-report.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import { cleanEngineHtml, planProblems, readingStatus, standardPlan } from "./build-report.mjs";
import { captureParts, photoPaths } from "./fetch-capture.mjs";
import { readFileSync } from "node:fs";

test("the standard's pages are fixed, whatever the plan asked for", () => {
  const p = standardPlan({ walls: [{}], markup: { report: { include: { isometric: true, notes: true, method: true } } } });
  assert.deepEqual(p.markup.report.include, { isometric: false, roomPages: false, unfoldedRooms: false, elevations: true,
    notes: false, readingsTable: true, method: false, quotation: false });
  assert.equal(standardPlan({ walls: [{}], markup: { report: { notToScale: true } } }).markup.report.include.elevations, false);
  assert.equal(standardPlan({ markup: {} }).markup.report.include.elevations, false);
});

test("reading status uses the job's thresholds", () => {
  assert.equal(readingStatus({ value: 54 }, 10, 20)[0], "Wet");
  assert.equal(readingStatus({ value: 14 }, 10, 20)[0], "Elevated");
  assert.equal(readingStatus({ value: 8 }, 10, 20)[0], "Dry");
  assert.equal(readingStatus({ value: 0, reference: true }, 10, 20)[0], "Dry reference");
});

test("engine words: job wording, no em dashes, not-to-scale strips sizes", () => {
  const h = cleanEngineHtml('<td>Remove other</td> — <g class="scale-bar"><x/></g><t>3.2 m²</t>', {
    notToScale: true, wording: [["Remove other", "Scrape paint and white set"]] });
  assert.equal(h, '<td>Scrape paint and white set</td> · <t></t>');
});

// Butler (SWRESTO-261800) as the app saved it: 16 meter photos tagged
// Overview with no number, one real reading, no findings or marked-up photos.
function rawButler() {
  const photos = Array.from({ length: 16 }, (_, i) => ({ n: i + 1, id: `p-${i}`, kind: "photo", note: "Overview",
    photo: `photos/p-${i}.jpg`, pos: [0.5, 0.5], material: "wall" }));
  return { walls: [{ id: "w2" }], markup: { report: { approximate: true }, thresholds: { wet: 20, damp: 15 },
    readings: [...photos, { n: 1, id: "m1", kind: "reading", value: 42, wallId: "w2", height: 0.9, photo: "photos/m1.jpg" }] } };
}

test("a raw capture is refused with the work still to do", () => {
  const problems = planProblems(standardPlan(rawButler())).join("\n");
  assert.match(problems, /findings is missing/);
  assert.match(problems, /claimRef is missing/);
  assert.match(problems, /photoMarkups has 0 photos/);
  assert.match(problems, /16 photo-only entries/);
  assert.match(problems, /meter is missing/);
  assert.match(problems, /visits is missing/);
});

test("photos the walk-through tagged as not the meter are no work to do", () => {
  const plan = JSON.parse(readFileSync(new URL("./example-butler-SWRESTO-261800.plan.json", import.meta.url), "utf8"));
  const n = plan.markup.readings.length;
  for (const tag of ["overview", "damage", "builderPlan"]) plan.markup.readings.push({ id: tag, n: 1, kind: "photo", tag, note: "", photo: `photos/${tag}.jpg` });
  assert.deepEqual(planProblems(standardPlan(plan)), []);
  assert.equal(standardPlan(plan).markup.readings.length, n);
  plan.markup.readings.push({ id: "m", n: 2, kind: "photo", tag: "meter", needsValue: true, photo: "photos/m.jpg" });
  assert.match(planProblems(standardPlan(plan)).join("\n"), /1 photo-only entries \(photos\/m.jpg/);
});

test("a reading with no number is refused", () => {
  const plan = JSON.parse(readFileSync(new URL("./example-butler-SWRESTO-261800.plan.json", import.meta.url), "utf8"));
  assert.deepEqual(planProblems(standardPlan(plan)), []);
  plan.markup.readings[0].value = null;
  assert.match(planProblems(standardPlan(plan)).join("\n"), /have no value/);
});

test("the capture's photo paths map to its signed links", () => {
  const plan = rawButler();
  const { links } = captureParts({ plan, files: [{ path: "photos/p-0.jpg", signed_url: "https://x/p0" }, { path: "audio/1.m4a" }] });
  assert.equal(links.get("photos/p-0.jpg"), "https://x/p0");
  assert.equal(links.size, 1);
  assert.equal(photoPaths(plan).length, 17);
  assert.throws(() => captureParts({ summary: {} }), /no plan/);
});
