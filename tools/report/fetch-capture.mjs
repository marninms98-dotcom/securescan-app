#!/usr/bin/env node
/**
 * Turn a SecureScan capture into a working folder for build-report.mjs.
 *
 *   node tools/report/fetch-capture.mjs capture.json work/
 *
 * capture.json is the answer of SecureSuite's sw_get_scan_job, saved as it
 * came (section "plan" is enough: it carries the plan and the signed file
 * links). The script writes work/plan.json (the plan exactly as the app saved
 * it, with the job's claim reference left for you to fill) and downloads every
 * photo the plan names into work/photos/, so the photo paths in the plan work
 * as they are. Signed links last two hours: run it straight after the read.
 *
 * It then prints what the plan still needs before it is a report (the same
 * check build-report.mjs runs), so you know the work left: findings, the three
 * marked-up photos, and the number on every meter photo the app saved as an
 * Overview photo.
 */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { planProblems, standardPlan } from "./build-report.mjs";

export function captureParts(capture) {
  const c = capture && typeof capture === "object" ? capture : {};
  const plan = c.plan && typeof c.plan === "object" ? c.plan : null;
  if (!plan) throw new Error("capture.json has no plan: save the sw_get_scan_job answer (section plan or all)");
  const files = Array.isArray(c.files) ? c.files : [];
  const links = new Map();
  for (const f of files) {
    if (f && typeof f.path === "string" && typeof f.signed_url === "string" && f.signed_url) links.set(f.path, f.signed_url);
  }
  return { plan, links, summary: c.summary || null };
}

/** Every photo path the plan names (readings, photo markups). */
export function photoPaths(plan) {
  const m = plan.markup || {};
  const out = new Set();
  for (const it of [...(m.readings || []), ...(m.photoMarkups || [])]) {
    if (it && typeof it.photo === "string" && it.photo && !/^(data:|https?:)/.test(it.photo)) out.add(it.photo);
  }
  return [...out];
}

async function main() {
  const [capturePath, outDir] = process.argv.slice(2);
  if (!capturePath || !outDir) {
    console.error("usage: node tools/report/fetch-capture.mjs <capture.json> <work-dir>");
    process.exit(2);
  }
  const { plan, links, summary } = captureParts(JSON.parse(readFileSync(capturePath, "utf8")));
  const dir = resolve(outDir);
  mkdirSync(dir, { recursive: true });
  const fetched = [];
  const missing = [];
  for (const p of photoPaths(plan)) {
    const url = links.get(p);
    if (!url) { missing.push(p); continue; }
    const res = await fetch(url);
    if (!res.ok) { missing.push(`${p} (${res.status})`); continue; }
    const target = join(dir, p);
    mkdirSync(dirname(target), { recursive: true });
    writeFileSync(target, Buffer.from(await res.arrayBuffer()));
    fetched.push(p);
  }
  writeFileSync(join(dir, "plan.json"), JSON.stringify(plan, null, 2));
  console.log(JSON.stringify({
    ok: missing.length === 0,
    plan: join(dir, "plan.json"),
    capture: summary ? { id: summary.id, job: summary.title, scan_source: summary.scan_source } : null,
    photos: fetched.length,
    missing_photos: missing,
    still_to_do: planProblems(standardPlan(plan)),
  }, null, 2));
}

if (import.meta.url === pathToFileURL(process.argv[1] || "").href) {
  main().catch((e) => { console.error(e); process.exit(1); });
}
