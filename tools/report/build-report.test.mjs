// node --test tools/report/build-report.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import { cleanEngineHtml, readingStatus, standardPlan } from "./build-report.mjs";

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
