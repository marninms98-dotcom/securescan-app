/* The JavaScript moisture model against the iOS test suite's own cases
   (ios/SecureScanTests/Moisture*Tests.swift): the same fixtures, the same assertions.
   Run:  node web/test/moisture-engine.test.js */
'use strict';
const assert = require('assert');
const M = require('../moisture-engine.js');

const results = [];
function test(name, fn) {
  try { fn(); results.push([true, name]); console.log('  PASS ' + name); }
  catch (e) { results.push([false, name]); console.log('  FAIL ' + name + '\n       ' + String(e && e.stack || e).split('\n').slice(0, 3).join('\n       ')); }
}
const rect = (x0, y0, x1, y1) => [[x0, y0], [x1, y0], [x1, y1], [x0, y1]];
const wall = (id, a, b) => ({ id, a, b, height: 2.4 });

function ensuitePlan(readings = true) {
  const rs = [];
  if (readings) {
    [[0.2, 31], [0.6, 28], [1.0, 24], [1.4, 18]].forEach(([y, v], k) => rs.push({ id: 'm' + (k + 1), n: k + 1, pos: [2, y], wallId: 'wS', wallT: y / 2.4,
      height: 0.05, side: 'b', material: 'skirting', value: v }));
    rs.push({ id: 'm5', n: 5, pos: [2, 0.5], wallId: 'wS', wallT: 0.5 / 2.4, height: 0.3, side: 'a', material: 'wall tile', value: 14 });
    rs.push({ id: 'm6', n: 6, pos: [3.3, 1.0], material: 'floor', value: 11 });
    rs.push({ id: 'm7', n: 7, pos: [4.5, 2.0], material: 'floor', value: 10 });
    rs.push({ id: 'm8', n: 8, pos: [3.0, 3.1], material: 'floor', value: 12 });
    rs.push({ id: 'm9', n: 9, pos: [5.6, 1.0], wallId: 'wB2', wallT: 1.0 / 3.6, height: 0.05, side: 'a', material: 'skirting', value: 10, reference: true });
  }
  return {
    version: 1, id: 'ensuite-case',
    walls: [wall('wS', [2, 0], [2, 2.4]), wall('wE1', [0, 0], [2, 0]), wall('wE2', [2, 2.4], [0, 2.4]), wall('wE3', [0, 2.4], [0, 0]),
      wall('wB1', [2, 0], [5.6, 0]), wall('wB2', [5.6, 0], [5.6, 3.6]), wall('wB3', [5.6, 3.6], [2, 3.6]), wall('wB4', [2, 3.6], [2, 2.4])],
    openings: [{ id: 'o1', type: 'door', wallId: 'wS', a: [2, 1.5], b: [2, 2.3], height: 2.04, sill: 0 },
      { id: 'o2', type: 'door', wallId: 'wB3', a: [3.0, 3.6], b: [3.82, 3.6], height: 2.04, sill: 0 }],
    rooms: [{ id: 'r1', name: 'Ensuite', polygon: rect(0, 0, 2, 2.4) }, { id: 'r2', name: 'Bedroom', polygon: [[2, 0], [5.6, 0], [5.6, 3.6], [2, 3.6]] }],
    objects: [],
    markup: {
      sources: [{ id: 's1', pos: [2, 0.5], label: 'Shower mixer', wallId: 'wS', wallT: 0.5 / 2.4, height: 1.0, side: 'cavity' }],
      readings: rs, thresholds: { damp: 15, wet: 20 },
      floors: [{ id: 'f1', polygon: rect(0, 0, 2, 2.4), type: 'tile' }, { id: 'f2', polygon: rect(2, 0, 5.6, 3.6), type: 'carpet' }],
      floorThresholds: [{ id: 't1', a: [2, 1.5], b: [2, 2.3], type: 'strip' }], affected: [], removals: [],
    },
  };
}
function twoRooms(door, covering = 'carpet') {
  return {
    walls: [wall('wS', [4, 0], [4, 3]), wall('n1', [0, 0], [4, 0]), wall('n2', [4, 0], [8, 0]), wall('e', [8, 0], [8, 3]),
      wall('s2', [8, 3], [4, 3]), wall('s1', [4, 3], [0, 3]), wall('west', [0, 3], [0, 0])],
    openings: door ? [{ id: 'd1', type: 'door', wallId: 'wS', a: [4, 1.1], b: [4, 1.9] }] : [],
    rooms: [{ id: 'A', name: 'Room A', polygon: rect(0, 0, 4, 3) }, { id: 'B', name: 'Room B', polygon: rect(4, 0, 8, 3) }],
    markup: { floors: [{ id: 'fA', polygon: rect(0, 0, 4, 3), type: covering }, { id: 'fB', polygon: rect(4, 0, 8, 3), type: covering }], sources: [], readings: [] },
  };
}
function oneRoom(covering) {
  const c = rect(0, 0, 6, 4);
  return { walls: [0, 1, 2, 3].map(i => wall('w' + (i + 1), c[i], c[(i + 1) % 4])), rooms: [{ id: 'r1', name: 'Living', polygon: c }],
    markup: { floors: [{ id: 'f1', polygon: c, type: covering }], sources: [], readings: [] } };
}
const floorSource = (p, type = 'flexiHose') => ({ id: 's1', label: type, type, pos: p });
const floorReading = (id, p, v) => ({ id, pos: p, value: v, material: 'floor' });
const solve = plan => { const r = M.run(M.input(plan)); return [r, M.report(r)]; };
const wetAt = (r, p) => { const c = r.grid.nearestFloorCell(p, 0.15); return c === null ? null : r.wetness[c]; };
const wallWet = (r, id, side, along, h) => { const wi = r.input.walls.findIndex(w => w.id === id); const c = r.grid.wallCell(wi, side, along, h); return c === null ? null : r.wetness[c]; };
const floorWet = (rep, room) => (rep.floors.find(f => f.roomId === room) || { wetArea: { total: 0 } }).wetArea.total;
const face = (rep, w, s) => rep.faces.find(f => f.wallId === w && f.side === s);

console.log('moisture engine (JS port)');

test('owner ensuite case: every reading honoured, bedroom face wetter than the tiles, one source explains it', () => {
  const [r, rep] = solve(ensuitePlan());
  for (const [id, along, st] of [['m1', 0.2, 'wet'], ['m2', 0.6, 'wet'], ['m3', 1.0, 'wet'], ['m4', 1.4, 'damp']]) {
    assert.strictEqual(M.stateOf(wallWet(r, 'wS', 'b', along, 0.05)), st, 'reading ' + id);
  }
  for (const p of [[3.3, 1.0], [4.5, 2.0], [3.0, 3.1]]) assert.ok(wetAt(r, p) < M.DAMP, 'dry reading at ' + p);
  const bed = face(rep, 'wS', 'b'), ens = face(rep, 'wS', 'a');
  assert.ok(bed && ens);
  assert.strictEqual(ens.lining, 'tiled');
  assert.ok(bed.wetArea.total > 0.3, 'bed wet ' + bed.wetArea.total);
  assert.ok(bed.wetArea.total > 2 * ens.wetArea.total);
  assert.ok(bed.wetArea.measured > 0);
  assert.ok(bed.tideLine.length > 0 && bed.maxHeight > 0.15 && bed.maxHeight < 1.05, 'max height ' + bed.maxHeight);
  const cav = rep.cavities.find(c => c.wallId === 'wS');
  assert.ok(cav && cav.wetLength > 0.5);
  const bf = rep.floors.find(f => f.roomId === 'r2');
  assert.ok(bf && bf.wetArea.total > 0.2 && bf.wetArea.total < 6, 'bedroom floor ' + (bf && bf.wetArea.total));
  assert.ok(wetAt(r, [2.1, 0.5]) > M.DAMP);
  const strip = rep.suggestions.find(s => s.kind === 'stripLining' && s.wallId === 'wS' && s.side === 'b');
  assert.ok(strip && [600, 900].includes(strip.cutHeightMm), 'cut ' + (strip && strip.cutHeightMm));
  assert.ok(rep.suggestions.some(s => s.kind === 'removeSkirting' && s.wallId === 'wS' && s.side === 'b'));
  assert.ok(!rep.suggestions.some(s => s.kind === 'stripLining' && s.side === 'a' && s.wallId === 'wS'));
  assert.deepStrictEqual(r.hints.map(h => h.message), []);
  assert.deepStrictEqual(r.fit.atBounds, []);
  assert.ok(rep.totals.wallLining.estimated + rep.totals.floor.estimated > 0);
  assert.ok(rep.totals.wallLining.measured > 0);
  console.log('       ensuite: ' + r.fit.evaluations + ' fit solves, ' + r.ms + ' ms, bedroom floor ' + bf.wetArea.total + ' m2, face ' + bed.wetArea.total + ' m2, cut ' + strip.cutHeightMm);
});

test('cavity leak in a shared wall wets both rooms, symmetric, all estimated', () => {
  const p = twoRooms(false);
  p.markup.sources = [{ id: 's1', label: 'Burst pipe in wall', type: 'pipe', pos: [4, 1.5], wallId: 'wS', height: 0.8, side: 'cavity' }];
  const [r, rep] = solve(p);
  const a = face(rep, 'wS', 'a'), b = face(rep, 'wS', 'b');
  assert.ok(a.wetArea.total > 0.2 && b.wetArea.total > 0.2);
  assert.ok(floorWet(rep, 'A') > 0.1 && floorWet(rep, 'B') > 0.1);
  assert.ok(Math.abs(a.wetArea.total - b.wetArea.total) <= 0.15 * Math.max(a.wetArea.total, 0.1));
  assert.strictEqual(rep.totals.wallLining.measured, 0);
  assert.ok(rep.totals.wallLining.estimated > 0);
  assert.strictEqual(M.stateOf(wetAt(r, [0.3, 0.3])), 'dry');
});

test('carpet spreads further than tile', () => {
  const area = {}, reach = {};
  for (const cov of ['carpet', 'tile', 'vinyl']) {
    const p = oneRoom(cov); p.markup.sources = [floorSource([1.5, 2.0])];
    const [r, rep] = solve(p);
    area[cov] = floorWet(rep, 'r1');
    let x = 1.5; while (x < 6 && (wetAt(r, [x, 2.05]) || 0) >= M.DAMP) x += 0.1;
    reach[cov] = x - 1.5;
  }
  assert.ok(area.carpet > area.tile * 1.2, JSON.stringify(area));
  assert.ok(reach.carpet > reach.tile);
  assert.ok(area.tile > 0.5);
});

test('doorway threshold reduces spread; a wall with no door stops it', () => {
  const wetB = {};
  for (const type of ['none', 'strip', 'sealed']) {
    const p = twoRooms(true, 'vinyl'); p.markup.sources = [floorSource([3.2, 1.5])];
    p.markup.floorThresholds = [{ id: 't1', a: [4, 1.1], b: [4, 1.9], type }];
    wetB[type] = floorWet(solve(p)[1], 'B');
  }
  assert.ok(wetB.none > 0.5, JSON.stringify(wetB));
  assert.ok(wetB.strip < wetB.none && wetB.sealed < wetB.strip && wetB.sealed < 0.3 * wetB.none);
  const closed = twoRooms(false, 'vinyl'); closed.markup.sources = [floorSource([3.2, 1.5])];
  assert.ok(floorWet(solve(closed)[1], 'B') < wetB.none);
});

test('a dry reading stops the spread and is marked measured', () => {
  const p = oneRoom('carpet'); p.markup.sources = [floorSource([1.5, 2.0])];
  const [free, frep] = solve(p);
  const q = [3.6, 2.0];
  assert.ok(wetAt(free, q) >= M.DAMP, 'precondition');
  p.markup.readings = [floorReading('m1', q, 10), floorReading('m2', [1.6, 2.1], 35)];
  const [fit, rep] = solve(p);
  assert.ok(fit.fit.fitted);
  assert.ok(wetAt(fit, q) < M.DAMP && wetAt(fit, [4.2, 2.0]) < M.DAMP);
  assert.ok(floorWet(rep, 'r1') < floorWet(frep, 'r1'));
  assert.ok(wetAt(fit, [1.6, 2.1]) >= M.WET);
  assert.ok(fit.params.volumes.s1 < free.params.volumes.s1);
  assert.strictEqual(fit.provenance[fit.grid.floorCell(q)], 'measured');
  assert.ok(fit.fit.checks.every(c => c.explained));
});

test('a wet reading far from the source flags a second source', () => {
  const p = twoRooms(true, 'carpet'); p.markup.sources = [floorSource([1.0, 1.5])];
  p.markup.readings = [floorReading('m1', [1.2, 1.5], 30), floorReading('m2', [3.2, 1.5], 10), floorReading('m3', [5.0, 1.5], 11),
    { id: 'm4', n: 4, pos: [8, 2.0], value: 30, wallId: 'e', height: 0.05, material: 'skirting' }];
  const [r] = solve(p);
  const h = r.hints[0];
  assert.ok(h, 'a hint');
  assert.deepStrictEqual(h.readingIds, ['m4']);
  assert.strictEqual(h.roomId, 'B'); assert.strictEqual(h.wallId, 'e');
  assert.ok(h.improvement > 0.3, 'improvement ' + h.improvement);
  assert.ok(/second source is likely/.test(h.message), h.message);
  assert.strictEqual(r.fit.checks.find(c => c.readingId === 'm4').explained, false);
  assert.ok(wallWet(r, 'e', 'a', 2.0, 0.05) >= M.WET);
  assert.ok(wallWet(r, 'e', 'a', 2.25, 0.05) >= M.DAMP);
  assert.ok(wetAt(r, [5.0, 1.5]) < M.DAMP);
});

test('scoper brush overrides the physics and the readings, labelled scoper', () => {
  const p = ensuitePlan();
  p.markup.moistureModel = { tweaks: [{ id: 'k1', kind: 'brush', surface: 'floor', points: [[4.0, 0.5]], radius: 0.3, state: 'wet' },
    { id: 'k2', kind: 'brush', surface: 'floor', points: [[2.15, 0.6]], radius: 0.2, state: 'dry' }] };
  const [r] = solve(p);
  assert.ok(wetAt(r, [4.0, 0.5]) >= 0.5);
  assert.strictEqual(r.provenance[r.grid.floorCell([4.0, 0.5])], 'scoper');
  assert.ok(wetAt(r, [2.15, 0.6]) <= 0.05);
});

test('scoper barrier stops floor spread', () => {
  const p = oneRoom('carpet'); p.markup.sources = [floorSource([1.5, 2.0])];
  const free = floorWet(solve(p)[1], 'r1');
  p.markup.moistureModel = { tweaks: [{ id: 'b', kind: 'barrier', points: [[2.2, 0], [2.2, 4]] }] };
  const [r, rep] = solve(p);
  assert.ok(wetAt(r, [2.6, 2.0]) < M.DAMP);
  assert.ok(floorWet(rep, 'r1') > 0 && floorWet(rep, 'r1') <= free + 1e-9);
});

test('same input, same output', () => {
  const a = solve(ensuitePlan())[0], b = solve(ensuitePlan())[0];
  assert.deepStrictEqual(Array.from(a.wetness), Array.from(b.wetness));
});

test('a dry floor reading dries the floor around it, not just a dot (and never across a wall)', () => {
  const p = oneRoom('carpet'); p.markup.sources = [floorSource([1.5, 2.0])];
  const [free] = solve(p);
  const near = [3.3, 2.0], beyond = [3.6, 2.4];
  assert.ok(wetAt(free, near) >= M.DAMP && wetAt(free, beyond) >= M.DAMP, 'precondition: physics alone wets both');
  // a dry reading 0.5 m short of them: the fit can't make the source smaller (fixed), so only the correction can dry them
  p.markup.sources[0].intensity = 'heavy';
  p.markup.readings = [floorReading('m1', [2.9, 2.0], 9)];
  const [r] = solve(p);
  assert.ok(wetAt(r, [2.9, 2.0]) < M.DAMP, 'the reading itself');
  // the source is fixed at heavy, so the physics stays saturated; the reading still takes 0.4 m beyond it below wet
  assert.ok(wetAt(r, near) < M.WET, 'not wet 0.4 m away: ' + wetAt(r, near).toFixed(2));
  const pOff = JSON.parse(JSON.stringify(p));
  const rOff = M.run(M.input(pOff, null, { warpLength: 0 }));
  assert.ok(wetAt(r, near) < wetAt(rOff, near) - 0.4 && wetAt(r, beyond) < wetAt(rOff, beyond) - 0.2, 'drier 0.8 m away than with the dot-only pull: ' + wetAt(r, beyond).toFixed(2) + ' vs ' + wetAt(rOff, beyond).toFixed(2));
  // the other room is untouched by a reading in this one
  const t = twoRooms(false, 'carpet'); t.markup.sources = [{ id: 's1', label: 'pipe', type: 'pipe', pos: [4, 1.5], wallId: 'wS', height: 0.8, side: 'cavity' }];
  const [t0] = solve(t);
  t.markup.readings = [floorReading('m1', [3.7, 1.5], 9)];
  const [t1] = solve(t);
  const bSide = [4.25, 1.5];
  assert.ok(Math.abs(wetAt(t1, bSide) - wetAt(t0, bSide)) < 0.25, 'room B barely moves: ' + wetAt(t0, bSide).toFixed(2) + ' -> ' + wetAt(t1, bSide).toFixed(2));
});

test('wet readings right beside the leak are not a "second source"; a reading above 1.2 m is left out of the model', () => {
  const p = twoRooms(false, 'carpet');
  p.markup.sources = [{ id: 's1', label: 'Burst pipe', type: 'pipe', pos: [4, 1.5], wallId: 'wS', height: 1.15, side: 'cavity' }];
  p.markup.readings = [
    { id: 'm1', n: 1, pos: [4, 1.3], wallId: 'wS', side: 'b', height: 0.9, value: 52, material: 'wall' },
    { id: 'm2', n: 2, pos: [4, 1.8], wallId: 'wS', side: 'b', height: 1.0, value: 40, material: 'wall' },
    { id: 'm3', n: 3, pos: [4, 2.6], wallId: 'wS', side: 'b', height: 1.5, value: 17, material: 'wall' }];
  const [r] = solve(p);
  assert.ok(!r.fit.checks.some(c => c.readingId === 'm3'), 'm3 (1.5 m up) is not in the model');
  assert.deepStrictEqual(r.aboveBand, ['m3']);
  for (const h of r.hints) assert.ok(h.nearSource && !/second source/.test(h.message), h.message);
  assert.strictEqual(r.secondSourceLikely, false);
});

test('"measure here next": a guessed spot away from the readings, off the skirting; measuring there moves it on', () => {
  const p = oneRoom('carpet'); p.markup.sources = [floorSource([1.5, 2.0])];
  p.markup.readings = [floorReading('m1', [1.6, 2.0], 45)];
  const r = M.run(M.input(p));
  const nx = M.nextReading(r);
  assert.ok(nx && nx.surface === 'floor', JSON.stringify(nx));
  assert.ok(Math.hypot(nx.pos[0] - 1.6, nx.pos[1] - 2.0) >= 0.8, 'away from the reading');
  assert.ok(nx.pos[0] >= 0.25 && nx.pos[0] <= 5.75 && nx.pos[1] >= 0.25 && nx.pos[1] <= 3.75, 'off the skirting');
  assert.ok(/guess/.test(nx.message));
  p.markup.readings.push(floorReading('m2', nx.pos, 9));
  const nx2 = M.nextReading(M.run(M.input(p)));
  assert.ok(!nx2 || Math.hypot(nx2.pos[0] - nx.pos[0], nx2.pos[1] - nx.pos[1]) >= 0.8, 'moves on once measured');
  // nothing to suggest when there is no water
  const dry = oneRoom('carpet'); dry.markup.readings = [floorReading('m1', [3, 2], 9)];
  assert.strictEqual(M.nextReading(M.run(M.input(dry))), null);
});

test('a leak in a wall wets both sides; "measure here next" asks for the unmeasured side; the story names both rooms', () => {
  const p = twoRooms(false);
  // marked from room B (side b), as the app saves it: still a leak into the cavity
  p.markup.sources = [{ id: 's1', label: 'Pipe', type: 'pipe', pos: [4, 1.5], wallId: 'wS', height: 0.4, side: 'b' }];
  p.markup.readings = [0.9, 1.5, 2.1].map((y, k) => ({ id: 'm' + k, pos: [4, y], value: 30, material: 'wall', wallId: 'wS', height: 0.1, side: 'b' }));
  const r = M.run(M.input(p));
  assert.strictEqual(r.sources[0].loc.surface, 'cavity');
  assert.ok(wallWet(r, 'wS', 'a', 1.5, 0.1) >= M.DAMP, 'room A side is wet too');
  const nx = M.nextReading(r);
  assert.ok(nx && nx.otherSide && nx.wallId === 'wS' && nx.side === 'a', JSON.stringify(nx));
  assert.ok(/Room A side/.test(nx.message));
  const st = M.story(r).join('\n');
  assert.ok(/between Room A and Room B|between Room B and Room A/.test(st) && /both sides/.test(st), st);
  assert.ok(/Room A: .*no readings here yet/i.test(st), st);
  // the scoper says it only came out on side b: then it stays on that face
  p.markup.moistureModel = { tweaks: [{ id: 't1', kind: 'source', sourceId: 's1', placement: 'b' }] };
  assert.strictEqual(M.run(M.input(p)).sources[0].loc.surface, 'face');
});

test('a leak in a wall: wettest at and below the leak, fading along the bottom plate and out across the floor; dry above it', () => {
  const p = twoRooms(false);
  p.markup.sources = [{ id: 's1', label: 'Pipe', type: 'pipe', pos: [4, 1.5], wallId: 'wS', height: 0.6 }];
  const r = M.run(M.input(p));
  const base = a => wallWet(r, 'wS', 'a', a, 0.05);
  assert.ok(base(1.5) > base(0.8) && base(0.8) > base(0.3), 'the base fades away from below the leak: ' + [1.5, 0.8, 0.3].map(base).map(v => v.toFixed(2)));
  assert.ok(wallWet(r, 'wS', 'cavity', 1.5, 0.3) > wallWet(r, 'wS', 'cavity', 0.8, 0.3), 'the column below the leak is wetter than beside it');
  assert.ok(wallWet(r, 'wS', 'a', 1.5, 0.9) < M.DAMP, 'dry above the leak');
  assert.ok(wetAt(r, [3.8, 1.5]) > wetAt(r, [3.8, 0.3]), 'the floor is wettest where the water came out');
});

const failed = results.filter(r => !r[0]).length;
console.log(`\n${results.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
