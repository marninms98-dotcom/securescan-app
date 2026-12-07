#!/usr/bin/env node
/* Verifies (or with --write, synchronises) the standalone web sources that are inlined into web/editor.html:
   - web/glb-import.js           <-> <script id="glb-import">
   - web/moisture-engine.js      <-> <script id="moisture-engine">
   - web/sample-plan.json        <-> <script type="application/json" id="sample-plan">
   - web/sample-house-large.json <-> <script type="application/json" id="demo-large">
*/
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEB = path.resolve(__dirname, '..');
const EDITOR = path.join(WEB, 'editor.html');
const writeMode = process.argv.includes('--write');

const pairs = [
  { id: 'glb-import', file: 'glb-import.js', kind: 'js' },
  { id: 'moisture-engine', file: 'moisture-engine.js', kind: 'js' },
  { id: 'sample-plan', file: 'sample-plan.json', kind: 'json' },
  { id: 'demo-large', file: 'sample-house-large.json', kind: 'json' },
];

let html = fs.readFileSync(EDITOR, 'utf8');
let changed = false;
let failed = false;

for (const { id, file, kind } of pairs) {
  const re = new RegExp(`(<script\\b[^>]*\\bid="${id}"[^>]*>)([\\s\\S]*?)(<\\/script>)`);
  const match = html.match(re);
  if (!match) {
    console.error(`FAIL missing <script id="${id}"> in web/editor.html`);
    failed = true;
    continue;
  }
  const srcRaw = fs.readFileSync(path.join(WEB, file), 'utf8');
  const expected = kind === 'json'
    ? JSON.stringify(JSON.parse(srcRaw))
    : srcRaw.trim();
  const actual = kind === 'json'
    ? JSON.stringify(JSON.parse(match[2]))
    : match[2].trim();

  if (expected !== actual) {
    if (writeMode) {
      const replacement = `${match[1]}\n${srcRaw.trim()}\n${match[3]}`;
      html = html.replace(re, () => replacement);
      changed = true;
      console.log(`SYNC updated <script id="${id}"> from ${file}`);
    } else {
      console.error(`FAIL <script id="${id}"> in editor.html differs from web/${file} (run: node web/scripts/check-sync.mjs --write)`);
      failed = true;
    }
  } else {
    console.log(`OK   <script id="${id}"> matches web/${file}`);
  }
}

if (writeMode && changed) {
  fs.writeFileSync(EDITOR, html, 'utf8');
  console.log('Wrote updated web/editor.html');
}
process.exit(failed ? 1 : 0);
