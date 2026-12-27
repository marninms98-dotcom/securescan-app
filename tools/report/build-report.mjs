#!/usr/bin/env node
// Restoration inspection report, the Butler standard (owner-approved 4 Dec 2026,
// SWRESTO-261800). One command, any job:
//
//   node tools/report/build-report.mjs <plan.json> <out.pdf> [--chrome /path/to/chrome]
//
// The plan is a SecureScan plan (the capture as the app saved it, from
// sw_get_scan_job / scan-files/<id>/plan.json) with the report filled in under
// markup.report (title, claimRef, preparedBy/For, findings ...) and the three
// marked-up photos under markup.photoMarkups. See docs/RESTORATION-REPORT.md for
// what goes in it. This script does the rest the same way every time:
//
//   1. renders the plan through the SecureScan report engine (web/editor.html,
//      SecureScan.reportHTMLFlat("initial")) in headless Chrome;
//   2. keeps the standard pages only: cover, findings, works and drying plan,
//      the marked-up photos, the floor plan, the wall elevation(s) with the
//      readings table, then one page of reading photos (the meter display at each
//      reading). Evidence cards, room pages, 3D, unfolded rooms, removal
//      schedule, site notes and the method page are left out;
//   3. without a measured plan (markup.report.notToScale true) strips
//      dimensions, areas and the scale bar and says "Indicative layout, not to
//      scale";
//   4. renumbers pages and page references, and prints A4.
//
// It prints a JSON summary (pages, page kinds, engine errors) on stdout. It
// writes the PDF and nothing else: filing it on the job is the caller's step.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createRequire } from "node:module";

const here = dirname(fileURLToPath(import.meta.url));
const ENGINE = resolve(here, "../../web/editor.html");

function loadPlaywright() {
  const require = createRequire(import.meta.url);
  for (const id of ["playwright", "playwright-core"]) {
    try { return require(id); } catch { /* next */ }
  }
  // A global install (npm i -g playwright) is not on the local resolve path.
  const { execSync } = require("node:child_process");
  const root = execSync("npm root -g").toString().trim();
  return require(resolve(root, "playwright"));
}

function findChrome(explicit) {
  const candidates = [explicit, process.env.CHROME_PATH, "/usr/bin/google-chrome", "/usr/bin/chromium",
    "/usr/bin/chromium-browser", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"].filter(Boolean);
  for (const c of candidates) {
    try { readFileSync(c, { flag: "r" }); return c; } catch { /* next */ }
  }
  return undefined; // let Playwright use its own browser
}

const esc = (v) => String(v ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Status of one reading against the job's thresholds, as the engine colours it. */
export function readingStatus(r, damp, wet) {
  if (r.reference) return ["Dry reference", "#2e7d32"];
  if (r.value >= wet) return ["Wet", "#a12a1c"];
  if (r.value >= damp) return ["Elevated", "#b9770e"];
  return ["Dry", "#2e7d32"];
}

/** Text fixes on the engine's whole output, before pages are cut. Pure. */
export function cleanEngineHtml(html, { notToScale, wording = [] }) {
  let h = html;
  // The engine's fixed words for a removal item, swapped for the job's own
  // ("Remove other" -> "Scrape paint and white set"), from markup.report.wording.
  for (const pair of wording) {
    if (Array.isArray(pair) && pair.length === 2 && pair[0]) h = h.split(String(pair[0])).join(String(pair[1]));
  }
  // Voice quotes belong to the evidence cards, which this standard leaves out.
  h = h.replace(/<div class="rp-quote">.*?<\/small><\/div><\/div>/gs, "");
  h = h.replace("Spoken during the inspection and transcribed on the device, word for word.", "Assessor's site notes, summarised from the voice recording.");
  if (notToScale) {
    h = h.replace(/<g class="dim"[^>]*>.*?<\/g>/gs, "");
    h = h.replace(/<g class="scale-bar">.*?<\/g>/gs, "");
    h = h.replace(/>\d+(\.\d+)? m²</g, "><").replace(/ · \d+(\.\d+)? m²/g, "").replace(/>1 ?m</g, "><");
    h = h.replace("Numbered pins lead to the evidence card or table row for that item.", "Indicative layout, not to scale. Numbered pins lead to the evidence card or table row for that item.");
    h = h.replace(/<dd>(\d+) mm above floor<\/dd>/g, "<dd>About $1 mm above floor</dd>");
  }
  // House rule: no em dashes in anything a builder reads.
  h = h.replace(/ — /g, " · ").replace(/—/g, "-");
  return h;
}

const DROP = /^<section class="rp-page rp-(cards|room|overview|net|removals|notes|method)"/;

/** Cut the engine's pages down to the standard and add the reading photos page. Pure. */
export function assemble(html, plan) {
  const m = plan.markup || {};
  const rep = m.report || {};
  const thr = m.thresholds || { damp: 15, wet: 20 };
  const approx = rep.approximate !== false;
  const style = html.match(/<style>.*?<\/style>/s)[0].replace(/@page\{[^}]*\}/, "@page{size:210mm 297mm;margin:0}");
  const logo = (html.match(/<img class="rp-logo" src="(data:image[^"]+)"/) || [])[1] || "";
  let body = html.slice(html.indexOf("<body")); body = body.slice(body.indexOf(">") + 1, body.lastIndexOf("</body>"));
  const secs = body.split(/(?=<section class="rp-page)/).filter((x) => x.trim().startsWith("<section"));

  // A table the engine tacked onto a dropped page carries over to the next kept page.
  const keep = []; let carried = "";
  for (let x of secs) {
    if (DROP.test(x)) {
      const j = x.indexOf('<h1 class="rp-join"');
      if (j >= 0 && !/<h1 class="rp-join">(Method and limitations|Site notes|Removal schedule)/.test(x.slice(j))) {
        carried += x.slice(j, x.lastIndexOf('</div><footer class="rp-foot">'));
      }
      continue;
    }
    if (carried && x.includes('<div class="rp-body">')) {
      const k = x.indexOf('<div class="rp-body">') + '<div class="rp-body">'.length;
      x = x.slice(0, k) + carried.replace('<h1 class="rp-join"', "<h1") + x.slice(k).replace("<h1", '<h1 class="rp-join"');
      carried = "";
    }
    // Method or notes the engine joined onto a kept page are left out too.
    x = x.replace(/<h1 class="rp-join">(Method and limitations|Site notes|Removal schedule)<\/h1>.*?(?=<\/div><footer class="rp-foot">)/s, "");
    keep.push(x);
  }
  // Nothing kept after it (no elevation page): the carried table gets its own page.
  if (carried) {
    const last = keep[keep.length - 1];
    const head = (last.match(/<header class="rp-head">.*?<\/header>/s) || [""])[0];
    const foot = (last.match(/<footer class="rp-foot">.*?<\/footer>/s) || [""])[0];
    keep.push(`<section class="rp-page rp-findings">${head}<div class="rp-body">${carried.replace('<h1 class="rp-join"', "<h1")}</div>${foot}</section>`);
    carried = "";
  }

  // A "(continued)" works page holding one short block folds back into the page before it.
  const merged = [];
  for (const x of keep) {
    if (merged.length && x.includes('rp-cont">(continued)</span></h1>') && (x.match(/class="rp-sect"/g) || []).length <= 1 &&
        x.includes("Recommendation and drying plan")) {
      const inner = x.slice(x.indexOf("</h1>") + 5, x.lastIndexOf('</div><footer class="rp-foot">'));
      const prev = merged[merged.length - 1]; const cut = prev.lastIndexOf('</div><footer class="rp-foot">');
      merged[merged.length - 1] = prev.slice(0, cut) + inner + prev.slice(cut);
    } else merged.push(x);
  }

  // Reading photos: the meter display at each numbered reading.
  const shots = (m.readings || []).filter((r) => r.kind !== "photo" && typeof r.photo === "string" && r.photo.startsWith("data:image"));
  const noPhoto = (m.readings || []).filter((r) => r.kind !== "photo" && !(typeof r.photo === "string" && r.photo.startsWith("data:image")));
  const foot = (merged[1] || merged[0]).match(/<footer class="rp-foot">.*?<\/footer>/s)[0];
  if (shots.length) {
    const [cols, hgt] = shots.length <= 6 ? [3, 196] : shots.length <= 8 ? [4, 148] : [4, 118];
    const cells = shots.map((r) => {
      const [st, col] = readingStatus(r, thr.damp, thr.wet);
      const hmm = typeof r.height === "number" ? `${approx ? "about " : ""}${Math.round(r.height * 1000)} mm above floor` : "height not recorded";
      return `<figure style="margin:0"><div style="height:${hgt}px;border-radius:5px;overflow:hidden;background:#eef0f3">` +
        `<img src="${r.photo}" style="width:100%;height:100%;object-fit:cover;display:block"></div>` +
        `<figcaption style="margin-top:6px;font-size:8.2px;line-height:1.4;color:#3b4250">` +
        `<span style="display:inline-block;width:15px;height:15px;border-radius:8px;background:${col};color:#fff;font-weight:700;font-size:8px;line-height:15px;text-align:center;margin-right:5px">${esc(r.n)}</span>` +
        `<b style="font-size:13px;color:${col}">${esc(r.value)}%</b> <span style="color:#6b7080">${esc(st)} · ${esc(hmm)}</span><br>${esc(String(r.note || "").replace(/ Position along the wall approximate\.$/, ""))}</figcaption></figure>`;
    }).join("");
    const intro = rep.readingPhotosIntro ||
      ("The meter display at each reading. Numbers match the floor plan" + (merged.some((x) => x.includes('rp-page rp-elev"')) ? ", the wall elevation" : "") +
        " and the readings table." + (approx ? " Heights and positions are approximate unless read off a tape." : "") +
        (noPhoto.length ? ` ${noPhoto.map((r) => `Reading ${r.n}`).join(", ")} ${noPhoto.length > 1 ? "were" : "was"} entered without a photo.` : ""));
    const title = rep.title || "Water Damage Assessment";
    const head = `<header class="rp-head"><img class="rp-logo" src="${logo}" width="98.6" height="16" alt="SecureWorks Group"><div class="rp-htitle">${esc(title)}</div></header>`;
    const grid = `<section class="rp-page rp-findings" id="reading-photos">${head}<div class="rp-body"><h1>Reading photos</h1>` +
      `<p style="font-size:8.6px;color:#6b7080;margin:2px 0 12px">${esc(intro)}</p>` +
      `<div style="display:grid;grid-template-columns:repeat(${cols},1fr);gap:14px 12px">${cells}</div></div>${foot}</section>`;
    let at = -1;
    merged.forEach((x, k) => { if (x.includes('rp-page rp-elev"') || x.includes('rp-page rp-plan"')) at = k; });
    merged.splice(at + 1, 0, grid);
  }

  // Page numbers and page references, redone after the cut.
  const n = merged.length; const pageof = {};
  merged.forEach((x, k) => { for (const a of x.matchAll(/\sid="([^"]+)"/g)) if (!(a[1] in pageof)) pageof[a[1]] = k + 1; });
  const fallback = pageof["reading-photos"] || pageof["p-plan"] || 1;
  const out = merged.map((x, k) => x
    .replace(/Page \d+ of \d+/g, `Page ${k + 1} of ${n}`)
    .replace(/(<a href="#c-[^"]*"[^>]*>)p\.\s?\d+(<\/a>)/g, `$1p.${fallback}$2`)
    .replace(/href="#c-[^"]*"/g, `href="#${shots.length ? "reading-photos" : "p-plan"}"`)
    .replace(/(data-pref="([^"]+)">)p\.\D{0,3}\d+/g, (_s, a, id) => `${a}p. ${pageof[id] || fallback}`));
  let doc = out.join("")
    .replace("Numbered pins lead to the evidence card or table row for that item.", "Numbered pins match the reading photos and the readings table.")
    .replace(/(<th[^>]*>)Card(<\/th>)/g, "$1Photo$2");
  const kinds = merged.map((x) => (x.match(/<section class="rp-page ?([a-z-]*)/) || [])[1] || "");
  return { html: `<!doctype html><html><head><meta charset='utf-8'>${style}</head><body class='rp'>${doc}</body></html>`, pages: n, kinds };
}

/**
 * Photos may be given as a file path (relative to the plan file), an https URL
 * (the signed links sw_get_scan_job returns) or a data URL. Every one is turned
 * into a JPEG data URL, longest side 1600 px like the Trade app, and a marked-up
 * photo gets its pixel size, which the engine needs to place the marks.
 */
async function inlinePhotos(plan, baseDir, page) {
  const m = plan.markup || {};
  const items = [...(m.readings || []), ...(m.photoMarkups || [])].filter((x) => x && typeof x.photo === "string" && x.photo);
  for (const it of items) {
    let src = it.photo;
    if (!src.startsWith("data:")) {
      let bytes;
      if (/^https?:\/\//.test(src)) {
        const res = await fetch(src);
        if (!res.ok) throw new Error(`photo could not be fetched (${res.status}): ${src.slice(0, 80)}`);
        bytes = Buffer.from(await res.arrayBuffer());
      } else {
        bytes = readFileSync(resolve(baseDir, src));
      }
      const mime = bytes[0] === 0x89 ? "image/png" : bytes[0] === 0x52 ? "image/webp" : "image/jpeg";
      src = `data:${mime};base64,${bytes.toString("base64")}`;
    }
    const out = await page.evaluate(async (u) => {
      const img = new Image(); img.src = u; await img.decode();
      const k = Math.min(1, 1600 / Math.max(img.naturalWidth, img.naturalHeight));
      const c = document.createElement("canvas");
      c.width = Math.round(img.naturalWidth * k); c.height = Math.round(img.naturalHeight * k);
      c.getContext("2d").drawImage(img, 0, 0, c.width, c.height);
      return { url: k < 1 || !u.startsWith("data:image/jpeg") ? c.toDataURL("image/jpeg", 0.86) : u, size: [c.width, c.height] };
    }, src);
    it.photo = out.url;
    if ((m.photoMarkups || []).includes(it) && !Array.isArray(it.size)) it.size = out.size;
  }
}

/** A photo the walk-through camera says is not of the meter: a choice for the marked-up photos, not a missing number. */
const WIDE_TAGS = ["overview", "damage", "builderPlan"];
const isWidePhoto = (r) => r && r.kind === "photo" && WIDE_TAGS.includes(r.tag);

/**
 * What stops a plan becoming a Butler-standard report. A capture straight from
 * the app fails these on purpose: the builder of the report adds the findings,
 * the three marked-up photos and the number on every meter photo first.
 */
export function planProblems(plan) {
  const m = plan.markup || {};
  const rep = m.report || {};
  const problems = [];
  if (!rep.findings) problems.push("markup.report.findings is missing (docs/RESTORATION-REPORT.md)");
  if (!rep.claimRef) problems.push("markup.report.claimRef is missing (builder claim ref / PO)");
  const pms = m.photoMarkups || [];
  if (pms.length < 3 || pms.length > 4) problems.push(`markup.photoMarkups has ${pms.length} photos: the standard has three (the wet wall, the source, the other side), a fourth only when the job needs it (Gwelup)`);
  else if (pms.filter((p) => p && p.hero).length !== 1) problems.push("markup.photoMarkups needs exactly one hero photo (hero: true), the cover photo");
  const readings = m.readings || [];
  const photoOnly = readings.filter((r) => r && r.kind === "photo" && !isWidePhoto(r));
  if (photoOnly.length) {
    problems.push(`markup.readings has ${photoOnly.length} photo-only entries (${photoOnly.map((r) => r.photo || r.id).slice(0, 4).join(", ")}${photoOnly.length > 4 ? ", ..." : ""}): ` +
      "the app saved these as Overview photos. Turn each meter photo into a reading (value read off the display, wallId, height, a note saying it was read off the photo) or delete it.");
  }
  const noValue = readings.filter((r) => r && r.kind !== "photo" && r.kind !== "boundary" && !Number.isFinite(Number(r.value === null ? NaN : r.value)));
  if (noValue.length) problems.push(`markup.readings ${noValue.map((r) => "#" + (r.n ?? r.id)).join(", ")} have no value: read it off the meter photo or delete the reading`);
  if (!readings.some((r) => r && Number.isFinite(Number(r.value === null ? NaN : r.value)))) problems.push("markup.readings has no moisture reading with a value");
  if (!m.meter) problems.push("markup.meter is missing (the meter used, e.g. Ozito digital pin moisture meter)");
  if (!(m.visits || []).length) problems.push("markup.visits is missing (the attendance: date and who attended)");
  return problems;
}

/** The standard's include flags. The plan's own flags are overridden: the standard is fixed. */
export function standardPlan(plan) {
  const p = JSON.parse(JSON.stringify(plan));
  p.markup = p.markup || {};
  const rep = p.markup.report = p.markup.report || {};
  // Wide photos are for the marked-up photo pages; they are not points on the plan.
  if (Array.isArray(p.markup.readings)) p.markup.readings = p.markup.readings.filter((r) => !isWidePhoto(r));
  const hasWalls = Array.isArray(p.walls) && p.walls.length > 0 && !rep.notToScale;
  rep.type = "initial";
  rep.include = { isometric: false, roomPages: false, unfoldedRooms: false, elevations: hasWalls,
    notes: false, readingsTable: true, method: false, quotation: false };
  return p;
}

async function main() {
  const args = process.argv.slice(2);
  const ci = args.indexOf("--chrome"); const chromeArg = ci >= 0 ? args.splice(ci, 2)[1] : undefined;
  const ki = args.indexOf("--check"); const checkOnly = ki >= 0; if (checkOnly) args.splice(ki, 1);
  const [planPath, outPath] = args;
  if (!planPath || !outPath) {
    console.error("usage: node tools/report/build-report.mjs <plan.json> <out.pdf> [--chrome /path/to/chrome] [--check]");
    process.exit(2);
  }
  const plan = standardPlan(JSON.parse(readFileSync(planPath, "utf8")));
  const rep = plan.markup.report;
  const problems = planProblems(plan);
  if (problems.length) { console.error(JSON.stringify({ ok: false, problems }, null, 2)); process.exit(1); }
  if (checkOnly) { console.log(JSON.stringify({ ok: true, problems: [] }, null, 2)); return; }

  const { chromium } = loadPlaywright();
  const browser = await chromium.launch({ executablePath: findChrome(chromeArg), args: ["--no-sandbox"] });
  const errors = [];
  try {
    const page = await browser.newPage();
    page.on("pageerror", (e) => errors.push(String(e)));
    await page.goto(pathToFileURL(ENGINE).href); await page.waitForTimeout(300);
    await inlinePhotos(plan, dirname(resolve(planPath)), page);
    await page.evaluate((d) => { window.SecureScan.load(d); }, plan); await page.waitForTimeout(200);
    const raw = await page.evaluate((k) => window.SecureScan.reportHTMLFlat(k), "initial");
    if (!raw) throw new Error("the engine returned no report");
    const cleaned = cleanEngineHtml(raw, { notToScale: !!rep.notToScale, wording: rep.wording || [] });
    const built = assemble(cleaned, plan);
    const printer = await browser.newPage();
    await printer.setContent(built.html, { waitUntil: "load" }); await printer.waitForTimeout(400);
    // Engine pages are 595 x 842 CSS px: scale to true A4.
    const pdf = await printer.pdf({ width: "210mm", height: "297mm", scale: 1.333, preferCSSPageSize: false,
      printBackground: true, margin: { top: "0", right: "0", bottom: "0", left: "0" } });
    writeFileSync(outPath, pdf);
    console.log(JSON.stringify({ ok: errors.length === 0, out: outPath, pages: built.pages, kinds: built.kinds, engine_errors: errors }, null, 2));
  } finally {
    await browser.close();
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] || "").href) {
  main().catch((e) => { console.error(e); process.exit(1); });
}
