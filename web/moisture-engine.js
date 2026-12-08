/* SecureScan moisture model, JavaScript port (docs/MOISTURE.md).
 *
 * A line-for-line port of ios/SecureScan/Core/Moisture/*.swift (engine 1.0):
 * the same cells, links, free-water flood, wicking solve, fit to the readings,
 * "second source likely" hints, scoper tweaks and reports. The phone and the
 * report builder therefore draw the same physics from the same plan.json.
 *
 * Pure and dependency-free. Works as a plain <script> (attaches
 * globalThis.SecureScanMoisture) and as a CommonJS module (tests).
 *
 *   const M = SecureScanMoisture;
 *   const r = M.run(M.input(plan));      // MoistResult
 *   const rep = M.report(r);             // faces, cavities, floors, totals, suggestions
 *   const f = M.floorField(r);           // per-floor-cell wetness + provenance, for the heat map
 *
 * Points are [x, y] arrays in metres, plan coordinates (x right, y down the page).
 */
(function (root) {
'use strict';

// ---------- vectors ----------
const add = (a, b) => [a[0] + b[0], a[1] + b[1]];
const sub = (a, b) => [a[0] - b[0], a[1] - b[1]];
const mul = (a, k) => [a[0] * k, a[1] * k];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1];
const len = a => Math.hypot(a[0], a[1]);
const num = x => (typeof x === 'number' && isFinite(x)) ? x : (typeof x === 'string' && x.trim() !== '' && isFinite(+x) ? +x : null);
const pt = a => Array.isArray(a) && a.length >= 2 && num(a[0]) !== null && num(a[1]) !== null ? [num(a[0]), num(a[1])] : null;
const pts = a => Array.isArray(a) ? a.map(pt).filter(Boolean) : [];
const r3 = x => isFinite(x) ? Math.round(x * 1000) / 1000 : 0;
const r2 = x => isFinite(x) ? Math.round(x * 100) / 100 : 0;
const clamp = (x, a, b) => Math.min(Math.max(x, a), b);

// ---------- walls ----------
function wallOf(id, a, b, height) {
  const L = len(sub(b, a));
  const d = L > 1e-9 ? mul(sub(b, a), 1 / L) : [1, 0];
  const n = [-d[1], d[0]];
  return {
    id, a, b, height, length: L, dir: d, normal: n,
    point: s => add(a, mul(d, s)),
    along: p => dot(sub(p, a), d),
    offset: p => dot(sub(p, a), n),
  };
}

const sideSign = s => s === 'a' ? 1 : s === 'b' ? -1 : 0;
function parseSide(any) {
  if (typeof any === 'string') {
    const s = any.toLowerCase();
    if (s === 'a' || s === 'b' || s === 'cavity') return s;
    if (s === '+1' || s === '1') return 'a';
    if (s === '-1') return 'b';
    return null;
  }
  const n = num(any);
  if (n !== null) { if (n > 0) return 'a'; if (n < 0) return 'b'; }
  return null;
}

// ---------- materials ----------
const COVERINGS = ['carpet', 'timber', 'laminate', 'vinyl', 'tile', 'concrete', 'other'];
function parseCovering(s) {
  if (typeof s !== 'string') return 'other';
  s = s.toLowerCase();
  if (COVERINGS.includes(s)) return s;
  if (s.includes('carpet')) return 'carpet';
  if (s.includes('tile')) return 'tile';
  if (s.includes('vinyl') || s.includes('lino')) return 'vinyl';
  if (s.includes('lamin') || s.includes('floating') || s.includes('hybrid')) return 'laminate';
  if (s.includes('timber') || s.includes('wood') || s.includes('board')) return 'timber';
  if (s.includes('concrete') || s.includes('slab')) return 'concrete';
  return 'other';
}
const FLOOR = {
  carpet: { wick: 1.10, dryHours: 72, capacity: 4.0, wetLevel: 1.0 },
  timber: { wick: 0.50, dryHours: 96, capacity: 3.5, wetLevel: 0.9 },
  laminate: { wick: 0.60, dryHours: 96, capacity: 3.5, wetLevel: 0.9 },
  vinyl: { wick: 0.45, dryHours: 72, capacity: 4.0, wetLevel: 0.75 },
  tile: { wick: 0.30, dryHours: 36, capacity: 5.0, wetLevel: 0.6 },
  concrete: { wick: 0.40, dryHours: 120, capacity: 4.0, wetLevel: 0.8 },
  other: { wick: 0.55, dryHours: 72, capacity: 3.5, wetLevel: 0.85 },
};
const LININGS = {
  plasterboard: { name: 'plasterboard', wickAlong: 0.35, wickUp: 0.45, dryHours: 48, toCavity: 0.4, toFloor: 1.0, toPlate: 1.0, underSkirting: 0.5, capacity: 0.1, wetLevel: 0.9, fallSpeed: 0.02 },
  tiled: { name: 'tiled', wickAlong: 0.15, wickUp: 0.10, dryHours: 48, toCavity: 0.02, toFloor: 0.08, toPlate: 0.12, underSkirting: 0.04, capacity: 0.05, wetLevel: 0.5, fallSpeed: 0.02 },
  render: { name: 'render', wickAlong: 0.35, wickUp: 0.55, dryHours: 96, toCavity: 0.8, toFloor: 0.8, toPlate: 1.0, underSkirting: 0.3, capacity: 0.3, wetLevel: 0.9, fallSpeed: 0.01 },
};
function liningNamed(name) {
  switch (typeof name === 'string' ? name.toLowerCase() : '') {
    case 'plasterboard': case 'gyprock': case 'drywall': return LININGS.plasterboard;
    case 'tiled': case 'tile': case 'tiles': case 'waterproofed': case 'membrane': return LININGS.tiled;
    case 'render': case 'hardplaster': case 'hard plaster': case 'plaster': return LININGS.render;
    default: return null;
  }
}
const CORES = {
  stud: { wickAlong: 0.25, wickPlate: 0.8, wickUp: 0.15, dryHours: 120, fallSpeed: 0.5, capacity: 0.2, plateCapacity: 1.0, wetLevel: 1.0, trickleLevel: 0.5, freePlate: true },
  masonry: { wickAlong: 0.40, wickPlate: 0.40, wickUp: 0.50, dryHours: 168, fallSpeed: 0.05, capacity: 3.0, plateCapacity: 3.0, wetLevel: 0.9, trickleLevel: 0.9, freePlate: false },
};
function thresholdFactor(type) {
  switch (String(type || '').toLowerCase()) {
    case 'none': case 'flush': case '': return 1.0;
    case 'strip': case 'bar': case 'trim': return 0.35;
    case 'ramp': case 'reducer': return 0.25;
    case 'step': case 'raised': case 'hob': return 0.10;
    case 'sealed': case 'seal': case 'silicone': case 'waterstop': return 0.02;
    case 'barrier': case 'blocked': return 0;
    default: return 0.35;
  }
}
const doorwayFactor = (x, y) => x === y ? 0.7 : 0.35;

const SOURCE_TYPES = ['flexiHose', 'shower', 'pipe', 'roof', 'window', 'appliance', 'unknown'];
function inferSourceType(label) {
  const s = String(label || '').toLowerCase();
  if (s.includes('flexi') || s.includes('hose')) return 'flexiHose';
  if (s.includes('shower') || s.includes('mixer') || s.includes('bath') || s.includes('spout')) return 'shower';
  if (s.includes('roof') || s.includes('ceiling') || s.includes('gutter')) return 'roof';
  if (s.includes('window') || s.includes('door frame') || s.includes('sliding')) return 'window';
  if (s.includes('wash') || s.includes('dishwasher') || s.includes('appliance') || s.includes('fridge') ||
      s.includes('hot water') || s.includes('hws') || s.includes('tap')) return 'appliance';
  if (s.includes('pipe') || s.includes('plumb') || s.includes('burst')) return 'pipe';
  return 'unknown';
}
const PROFILES = {
  flexiHose: { placement: 'floor', litres: 40, hours: 24 },
  appliance: { placement: 'floor', litres: 25, hours: 24 },
  shower: { placement: 'cavity', litres: 1.5, hours: 720 },
  pipe: { placement: 'cavity', litres: 6, hours: 72 },
  roof: { placement: 'face', litres: 4, hours: 48 },
  window: { placement: 'face', litres: 2, hours: 48 },
  unknown: { placement: 'floor', litres: 8, hours: 72 },
};
function parseIntensity(any) {
  const n = num(any);
  if (n !== null) return n > 0 ? n : null;
  switch (typeof any === 'string' ? any.toLowerCase() : '') {
    case 'light': case 'slow': case 'minor': return 0.35;
    case 'moderate': case 'medium': return 1;
    case 'heavy': case 'major': return 3;
    case 'severe': case 'flood': return 8;
    default: return null;
  }
}
const intensityName = x => x < 0.6 ? 'light' : x < 1.8 ? 'moderate' : x < 5 ? 'heavy' : 'severe';

// ---------- meter scale ----------
const DAMP = 0.2, WET = 0.4;
function makeScale(t, references) {
  const damp = t.damp;
  const wet = Math.max(t.wet, t.damp + 0.5);
  const refs = (references || []).filter(v => v < t.damp).sort((a, b) => a - b);
  const median = refs.length ? refs[Math.floor(refs.length / 2)] : null;
  const base = Math.min(median !== null ? median : t.damp * 2 / 3, damp - 0.5);
  const saturated = wet + 2 * (wet - damp) + 10;
  return {
    base, damp, wet, saturated,
    wetness(v) {
      if (v <= base) return 0;
      if (v < damp) return DAMP * (v - base) / (damp - base);
      if (v < wet) return DAMP + (WET - DAMP) * (v - damp) / (wet - damp);
      return Math.min(1, WET + (1 - WET) * (v - wet) / (saturated - wet));
    },
    value(w) {
      if (w <= 0) return base;
      if (w < DAMP) return base + (damp - base) * w / DAMP;
      if (w < WET) return damp + (wet - damp) * (w - DAMP) / (WET - DAMP);
      return wet + (saturated - wet) * (Math.min(w, 1) - WET) / (1 - WET);
    },
    stateOfValue: v => v >= wet ? 'wet' : v >= damp ? 'damp' : 'dry',
  };
}
const stateOf = w => w >= WET ? 'wet' : w >= DAMP ? 'damp' : 'dry';

// ---------- geometry ----------
const G = {
  inside(p, poly) {
    if (!poly || poly.length < 3) return false;
    let c = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const a = poly[i], b = poly[j];
      if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) c = !c;
    }
    return c;
  },
  signedArea(poly) {
    if (!poly || poly.length < 3) return 0;
    let s = 0;
    for (let i = 0; i < poly.length; i++) { const a = poly[i], b = poly[(i + 1) % poly.length]; s += a[0] * b[1] - b[0] * a[1]; }
    return s / 2;
  },
  area(poly) { return Math.abs(G.signedArea(poly)); },
  cross(p, q, a, b) {
    const r = sub(q, p), s = sub(b, a);
    const den = r[0] * s[1] - r[1] * s[0];
    if (Math.abs(den) <= 1e-12) return null;
    const ap = sub(a, p);
    const u = (ap[0] * s[1] - ap[1] * s[0]) / den;
    const t = (ap[0] * r[1] - ap[1] * r[0]) / den;
    return u >= 0 && u <= 1 && t >= 0 && t <= 1 ? t : null;
  },
  extend(a, b, d) {
    const l = len(sub(b, a));
    if (l <= 1e-9) return [a, b];
    const u = mul(sub(b, a), 1 / l);
    return [sub(a, mul(u, d)), add(b, mul(u, d))];
  },
  distanceToSegment(p, a, b) {
    const ab = sub(b, a), l2 = dot(ab, ab);
    const t = l2 > 1e-12 ? clamp(dot(sub(p, a), ab) / l2, 0, 1) : 0;
    return len(sub(p, add(a, mul(ab, t))));
  },
  distanceToPolygonEdge(p, poly) {
    if (!poly || poly.length < 2) return Infinity;
    let d = Infinity;
    for (let i = 0; i < poly.length; i++) d = Math.min(d, G.distanceToSegment(p, poly[i], poly[(i + 1) % poly.length]));
    return d;
  },
};

// ---------- options ----------
function defaultOptions() {
  return { cellSize: 0.10, fitCellSize: 0.20, maxWallHeight: 1.2, hoursSinceEvent: null, fit: true, reach: 4.5,
    readingRadius: 0.4, floorReadingRadius: 0.25, residualLength: 0, warpLength: 1.5, maxIterations: 220, fitIterations: 60 };
}

// ---------- plan.json -> input (MoisturePlan.input) ----------
function input(plan, explicitVisit, options) {
  plan = plan || {};
  const inp = { walls: [], openings: [], rooms: [], floors: [], floorThresholds: [], sources: [], readings: [],
    thresholds: { damp: 15, wet: 20 }, tweaks: [], options: Object.assign(defaultOptions(), options || {}) };
  const markup = plan.markup && typeof plan.markup === 'object' ? plan.markup : {};
  const model = markup.moistureModel && typeof markup.moistureModel === 'object' ? markup.moistureModel : {};
  for (const w of Array.isArray(plan.walls) ? plan.walls : []) {
    const a = pt(w && w.a), b = pt(w && w.b);
    if (!w || typeof w.id !== 'string' || !a || !b) continue;
    const h = num(w.height);
    inp.walls.push(wallOf(w.id, a, b, h !== null && h > 0.3 ? h : 2.4));
  }
  (Array.isArray(plan.openings) ? plan.openings : []).forEach((o, k) => {
    const a = pt(o && o.a), b = pt(o && o.b);
    if (!a || !b) return;
    const type = typeof o.type === 'string' ? o.type : 'opening';
    const sill = num(o.sill), height = num(o.height);
    inp.openings.push({ id: typeof o.id === 'string' ? o.id : 'o' + (k + 1), type, wallId: typeof o.wallId === 'string' ? o.wallId : null, a, b,
      sill: sill !== null ? sill : (type === 'window' ? 0.9 : 0), height: height !== null ? height : (type === 'window' ? 1.2 : 2.04),
      isPassage: type === 'door' || type === 'opening' });
  });
  (Array.isArray(plan.rooms) ? plan.rooms : []).forEach((r, k) => {
    const poly = pts(r && r.polygon);
    if (poly.length < 3) return;
    inp.rooms.push({ id: typeof r.id === 'string' ? r.id : 'r' + (k + 1), name: typeof r.name === 'string' ? r.name : '', polygon: poly });
  });
  (Array.isArray(markup.floors) ? markup.floors : []).forEach((f, k) => {
    const poly = pts(f && f.polygon);
    if (poly.length < 3) return;
    inp.floors.push({ id: typeof f.id === 'string' ? f.id : 'f' + (k + 1), polygon: poly, covering: parseCovering(f.type) });
  });
  (Array.isArray(markup.floorThresholds) ? markup.floorThresholds : []).forEach((t, k) => {
    const a = pt(t && t.a), b = pt(t && t.b);
    if (!a || !b) return;
    inp.floorThresholds.push({ id: typeof t.id === 'string' ? t.id : 't' + (k + 1), a, b, type: typeof t.type === 'string' ? t.type : 'strip' });
  });
  if (markup.thresholds && typeof markup.thresholds === 'object') {
    const d = num(markup.thresholds.damp), w = num(markup.thresholds.wet);
    inp.thresholds = { damp: d !== null ? d : 15, wet: w !== null ? w : 20 };
  }
  (Array.isArray(markup.sources) ? markup.sources : []).forEach((s, k) => {
    const pos = pt(s && s.pos);
    if (!pos) return;
    const label = typeof s.label === 'string' ? s.label : '';
    const type = SOURCE_TYPES.includes(s.type) ? s.type : inferSourceType(label);
    const src = { id: typeof s.id === 'string' ? s.id : 's' + (k + 1), label, type, pos, wallId: typeof s.wallId === 'string' ? s.wallId : null,
      height: num(s.height), side: parseSide(s.side), onFloor: s.placement === 'floor', intensity: 1, intensityFixed: false };
    const i = parseIntensity(s.intensity);
    if (i !== null) { src.intensity = i; src.intensityFixed = true; }
    inp.sources.push(src);
  });

  const visit = explicitVisit || (typeof model.visit === 'string' ? model.visit : null);
  const visitOrder = {};
  (Array.isArray(markup.visits) ? markup.visits : []).forEach((v, i) => { if (v && typeof v.id === 'string' && !(v.id in visitOrder)) visitOrder[v.id] = i; });
  const all = Array.isArray(markup.readings) ? markup.readings : [];
  const latestMarkVisit = {};
  if (!visit) {
    for (const r of all) {
      if (!r || r.kind !== 'boundary' || typeof r.wallId !== 'string') continue;
      const o = visitOrder[r.visit || 'v1'] || 0;
      latestMarkVisit[r.wallId] = Math.max(r.wallId in latestMarkVisit ? latestMarkVisit[r.wallId] : -Infinity, o);
    }
  }
  all.forEach((r, k) => {
    if (!r || typeof r !== 'object') return;
    const kindName = typeof r.kind === 'string' ? r.kind : 'reading';
    if (kindName !== 'reading' && kindName !== 'boundary') return;
    let pos = pt(r.pos);
    const wallId = typeof r.wallId === 'string' ? r.wallId : null;
    const t = num(r.wallT);
    if (wallId && t !== null) { const w = inp.walls.find(x => x.id === wallId); if (w) pos = add(w.a, mul(sub(w.b, w.a), t)); }
    if (!pos) return;
    const n = num(r.n);
    const reading = { id: typeof r.id === 'string' ? r.id : 'm' + (k + 1), n: n !== null ? Math.trunc(n) : null,
      kind: kindName === 'boundary' ? 'boundary' : 'reading', value: null, material: typeof r.material === 'string' ? r.material : '',
      pos, wallId, height: num(r.height), side: parseSide(r.side), cam: pt(r.cam), reference: r.reference === true };
    const itemVisit = typeof r.visit === 'string' ? r.visit : 'v1';
    if (reading.kind === 'boundary') {
      if (visit) { if (itemVisit !== visit) return; }
      else if (reading.wallId && reading.wallId in latestMarkVisit) { if ((visitOrder[itemVisit] || 0) !== latestMarkVisit[reading.wallId]) return; }
    } else if (visit) {
      if (Array.isArray(r.history) && r.history.length) {
        const e = r.history.find(x => x && x.visit === visit);
        const x = e ? num(e.value) : null;
        if (x === null) return;
        reading.value = x;
      } else {
        const x = num(r.value);
        if (itemVisit !== visit || x === null) return;
        reading.value = x;
      }
    } else {
      const x = num(r.value);
      if (x === null) return;
      reading.value = x;
    }
    reading.isTiled = /til(e|ing)/i.test(reading.material);
    inp.readings.push(reading);
  });
  const h = num(model.hoursSinceEvent);
  if (h !== null && h > 0 && inp.options.hoursSinceEvent == null) inp.options.hoursSinceEvent = h;
  inp.tweaks = (Array.isArray(model.tweaks) ? model.tweaks : []).map(tweak).filter(Boolean);
  return inp;
}

const TWEAK_KINDS = ['brush', 'tideLine', 'floorOutline', 'barrier', 'source', 'lining', 'construction'];
function tweak(d) {
  if (!d || !TWEAK_KINDS.includes(d.kind)) return null;
  const t = { id: typeof d.id === 'string' ? d.id : d.kind, kind: d.kind,
    surface: ['floor', 'face', 'cavity'].includes(d.surface) ? d.surface : null,
    wallId: typeof d.wallId === 'string' ? d.wallId : null, side: parseSide(d.side), points: pts(d.points), radius: 0.25,
    state: ['dry', 'damp', 'wet'].includes(d.state) ? d.state : null, sourceId: typeof d.sourceId === 'string' ? d.sourceId : null,
    intensity: parseIntensity(d.intensity), sourceType: typeof d.type === 'string' ? d.type : null,
    placement: typeof d.placement === 'string' ? d.placement : null, value: typeof d.value === 'string' ? d.value : null,
    at: typeof d.at === 'string' ? d.at : null };
  if (!t.points.length) { const a = pt(d.a), b = pt(d.b); if (a && b) t.points = [a, b]; }
  if (!t.points.length) { const p = pt(d.pos); if (p) t.points = [p]; }
  const r = num(d.radius);
  if (r !== null && r > 0) t.radius = r;
  return t;
}

// ---------- setup ----------
function wallSetups(inp) {
  return inp.walls.map(w => {
    let masonry = false;
    for (const t of inp.tweaks) if (t.kind === 'construction' && t.wallId === w.id) {
      const v = (t.value || '').toLowerCase();
      masonry = v.startsWith('mason') || v.includes('brick');
    }
    const base = masonry ? LININGS.render : LININGS.plasterboard;
    let la = base, lb = base;
    for (const r of inp.readings) if (r.wallId === w.id && r.isTiled) {
      if (r.side === 'a') la = LININGS.tiled;
      if (r.side === 'b') lb = LININGS.tiled;
    }
    for (const t of inp.tweaks) if (t.kind === 'lining' && t.wallId === w.id) {
      const l = liningNamed(t.value);
      if (!l) continue;
      if (t.side === 'a') la = l; else if (t.side === 'b') lb = l;
    }
    return { core: masonry ? CORES.masonry : CORES.stud, masonry, liningA: la, liningB: lb, lining: s => s === 'b' ? lb : la };
  });
}
const barriersOf = inp => inp.tweaks.filter(t => t.kind === 'barrier' && t.points.length >= 2).map(t => [t.points[0], t.points[1]]);
function defaultCovering(name) {
  const n = String(name || '').toLowerCase();
  for (const k of ['bath', 'ensuite', 'en-suite', 'shower', 'laundry', 'wc', 'toilet', 'powder']) if (n.includes(k)) return 'tile';
  return 'other';
}
const harmonic = (a, b) => a + b > 0 ? 2 * a * b / (a + b) : 0;
const THRESHOLD_PENALTY = 0.5, UNDER_WALL_IN = 3.0, UNDER_WALL_OUT = 1.0;
const CLS = { floor: 0, faceAlong: 1, faceUp: 2, cavity: 3, lining: 4, plate: 5, faceFloor: 6, cavityFloor: 7 };

// ---------- grid ----------
class Grid {
  constructor(inp, cellSize) {
    this.h = Math.max(0.04, cellSize);
    this.input = inp;
    this.setups = wallSetups(inp);
    this.cells = []; this.links = []; this.walls = [];
    this.origin = [0, 0]; this.nx = 0; this.ny = 0; this.floorIndex = [];
    this.barriers = [];
    this.buildGaps();
    const flows = [];
    this.buildFloor(flows);
    this.buildWalls(flows);
    this.finish(flows);
  }
  get count() { return this.cells.length; }

  buildGaps() {
    const inp = this.input;
    this.gaps = inp.walls.map(() => []);
    for (const o of inp.openings) {
      let wi = o.wallId ? inp.walls.findIndex(w => w.id === o.wallId) : -1;
      if (wi < 0) {
        let best = [0, -1];
        inp.walls.forEach((w, i) => {
          if (w.length <= 0.05) return;
          const e = Math.max(Math.abs(w.offset(o.a)), Math.abs(w.offset(o.b)));
          const mid = (w.along(o.a) + w.along(o.b)) * 0.5;
          if (!(mid >= -0.05 && mid <= w.length + 0.05)) return;
          if (e < 0.1 && (best[1] < 0 || e < best[0])) best = [e, i];
        });
        wi = best[1];
      }
      if (wi < 0) continue;
      const w = inp.walls[wi];
      const s0 = Math.min(w.along(o.a), w.along(o.b)), s1 = Math.max(w.along(o.a), w.along(o.b));
      this.gaps[wi].push({ s0, s1, sill: o.sill, top: o.sill + o.height, passage: o.isPassage });
    }
  }

  crossing(p, q) {
    let doorway = false;
    const ws = this.input.walls;
    for (let i = 0; i < ws.length; i++) {
      const w = ws[i];
      const t = G.cross(p, q, w.a, w.b);
      if (t === null) continue;
      const s = t * w.length;
      if (this.gaps[i].some(g => g.passage && g.sill < 0.3 && s >= g.s0 - 0.02 && s <= g.s1 + 0.02)) doorway = true;
      else return { blocked: true, doorway: false };
    }
    return { blocked: false, doorway };
  }

  floorD(c) { const m = FLOOR[this.cells[c].covering || 'other']; return m.wick * m.wick / m.dryHours; }

  buildFloor(flows) {
    const inp = this.input, h = this.h;
    const all = inp.rooms.flatMap(r => r.polygon);
    if (!all.length) return;
    let lo = all[0].slice(), hi = all[0].slice();
    for (const p of all) { lo = [Math.min(lo[0], p[0]), Math.min(lo[1], p[1])]; hi = [Math.max(hi[0], p[0]), Math.max(hi[1], p[1])]; }
    if (![lo[0], lo[1], hi[0], hi[1]].every(isFinite)) return;
    const spanX = Math.max(0.1, hi[0] - lo[0]), spanY = Math.max(0.1, hi[1] - lo[1]);
    const rawNx = Math.max(1, Math.ceil(spanX / h - 1e-9)), rawNy = Math.max(1, Math.ceil(spanY / h - 1e-9));
    if (rawNx * rawNy > 250000) return;
    this.origin = lo; this.nx = rawNx; this.ny = rawNy;
    const nx = this.nx, ny = this.ny;
    this.floorIndex = new Array(nx * ny).fill(-1);
    const roomAreas = inp.rooms.map(r => G.area(r.polygon));
    const zoneAreas = inp.floors.map(z => G.area(z.polygon));
    for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
      const p = [lo[0] + (i + 0.5) * h, lo[1] + (j + 0.5) * h];
      let room = -1;
      inp.rooms.forEach((r, k) => { if (G.inside(p, r.polygon) && (room < 0 || roomAreas[k] < roomAreas[room])) room = k; });
      if (room < 0) continue;
      let zone = -1;
      inp.floors.forEach((z, k) => { if (G.inside(p, z.polygon) && (zone < 0 || zoneAreas[k] < zoneAreas[zone])) zone = k; });
      const cov = zone >= 0 ? inp.floors[zone].covering : defaultCovering(inp.rooms[room].name);
      const m = FLOOR[cov];
      this.floorIndex[j * nx + i] = this.cells.length;
      this.cells.push({ surface: 'floor', wall: -1, side: null, col: i, row: j, room, covering: cov, pos: p, along: 0, z: 0,
        area: h * h, capacity: m.capacity * h * h, wetLevel: m.wetLevel, dryRate: 1 / m.dryHours });
    }
    const barriers = barriersOf(inp).map(b => G.extend(b[0], b[1], 0.03));
    this.barriers = barriers;
    const thresholds = inp.floorThresholds.map(t => [G.extend(t.a, t.b, 0.05), t.type]);
    const linkPair = (c, n, diag) => {
      const p = this.cells[c].pos, q = this.cells[n].pos;
      if (barriers.some(b => G.cross(p, q, b[0], b[1]) !== null)) return;
      const x = this.crossing(p, q);
      if (x.blocked) return;
      let f = null;
      for (const t of thresholds) if (G.cross(p, q, t[0][0], t[0][1]) !== null) f = Math.min(f === null ? 1 : f, thresholdFactor(t[1]));
      if (f === null && x.doorway) f = doorwayFactor(this.cells[c].covering || 'other', this.cells[n].covering || 'other');
      const factor = f === null ? 1 : f;
      if (!(factor > 0)) return;
      if (!diag) {
        const k = harmonic(this.floorD(c), this.floorD(n)) / (h * h) * factor;
        this.links.push({ from: c, to: n, k0: k, kg: 0, cls: CLS.floor });
        this.links.push({ from: n, to: c, k0: k, kg: 0, cls: CLS.floor });
      }
      const cost = (diag ? h * Math.SQRT2 : h) + (1 / factor - 1) * THRESHOLD_PENALTY;
      flows.push([c, n, cost], [n, c, cost]);
    };
    for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
      const c = this.floorIndex[j * nx + i];
      if (c < 0) continue;
      for (const [di, dj] of [[1, 0], [0, 1]]) {
        if (i + di >= nx || j + dj >= ny) continue;
        const n = this.floorIndex[(j + dj) * nx + i + di];
        if (n >= 0) linkPair(c, n, false);
      }
      for (const di of [1, -1]) {
        if (i + di < 0 || i + di >= nx || j + 1 >= ny) continue;
        const n = this.floorIndex[(j + 1) * nx + i + di];
        if (n >= 0) linkPair(c, n, true);
      }
    }
  }

  floorCell(p) {
    if (!this.nx) return null;
    const i = Math.floor((p[0] - this.origin[0]) / this.h), j = Math.floor((p[1] - this.origin[1]) / this.h);
    if (i < 0 || j < 0 || i >= this.nx || j >= this.ny) return null;
    const c = this.floorIndex[j * this.nx + i];
    return c >= 0 ? c : null;
  }

  nearestFloorCell(p, maxDist = 0.5, room = null) {
    const direct = this.floorCell(p);
    if (direct !== null && (room === null || this.cells[direct].room === room)) return direct;
    if (!this.nx) return null;
    const ci = Math.floor((p[0] - this.origin[0]) / this.h), cj = Math.floor((p[1] - this.origin[1]) / this.h);
    const r = Math.ceil(maxDist / this.h);
    const j0 = Math.max(0, cj - r), j1 = Math.min(this.ny - 1, cj + r), i0 = Math.max(0, ci - r), i1 = Math.min(this.nx - 1, ci + r);
    if (j0 > j1 || i0 > i1) return null;
    let bestD = Infinity, best = -1;
    for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
      const c = this.floorIndex[j * this.nx + i];
      if (c < 0 || (room !== null && this.cells[c].room !== room)) continue;
      const d = len(sub(this.cells[c].pos, p));
      if (d <= maxDist && d < bestD) { bestD = d; best = c; }
    }
    return best >= 0 ? best : null;
  }

  roomIndex(p) {
    let best = -1, bestArea = Infinity;
    this.input.rooms.forEach((r, k) => { if (G.inside(p, r.polygon)) { const a = G.area(r.polygon); if (a < bestArea) { best = k; bestArea = a; } } });
    return best;
  }

  buildWalls(flows) {
    const inp = this.input, h = this.h;
    const maxH = Math.max(h, inp.options.maxWallHeight);
    inp.walls.forEach((w, wi) => {
      const L = w.length;
      if (L < 0.05) return;
      const cols = Math.max(1, Math.round(L / h));
      const cw = L / cols;
      const rows = Math.max(1, Math.ceil(Math.min(maxH, Math.max(w.height, h)) / h - 1e-9));
      const setup = this.setups[wi];
      const layout = { wall: wi, cols, rows, colWidth: cw, index: new Array(3 * cols * rows).fill(-1),
        faceRoom: [new Array(cols).fill(-1), new Array(cols).fill(-1)] };
      layout.cell = (side, col, row) => {
        if (col < 0 || col >= cols || row < 0 || row >= rows) return -1;
        const s = side === 'a' ? 0 : side === 'b' ? 1 : 2;
        return layout.index[(s * cols + col) * rows + row];
      };
      for (let c = 0; c < cols; c++) {
        const wp = w.point((c + 0.5) * cw);
        ['a', 'b'].forEach((side, k) => { layout.faceRoom[k][c] = this.roomIndex(add(wp, mul(w.normal, sideSign(side) * 0.15))); });
      }
      ['a', 'b', 'cavity'].forEach((side, k) => {
        for (let c = 0; c < cols; c++) {
          if (k < 2 && layout.faceRoom[k][c] < 0) continue;
          if (k === 2 && layout.faceRoom[0][c] < 0 && layout.faceRoom[1][c] < 0) continue;
          const s = (c + 0.5) * cw;
          for (let r = 0; r < rows; r++) {
            const z = (r + 0.5) * h;
            if (this.gaps[wi].some(g => s >= g.s0 && s <= g.s1 && z >= g.sill && z <= g.top)) continue;
            const cell = { surface: k < 2 ? 'face' : 'cavity', wall: wi, side, col: c, row: r, room: k < 2 ? layout.faceRoom[k][c] : -1,
              covering: null, pos: w.point(s), along: s, z, area: cw * h, capacity: 0, wetLevel: 1, dryRate: 0 };
            if (k < 2) {
              const lin = setup.lining(side);
              cell.capacity = lin.capacity * cw * h; cell.wetLevel = lin.wetLevel; cell.dryRate = 1 / lin.dryHours;
            } else {
              cell.capacity = (r === 0 ? setup.core.plateCapacity : setup.core.capacity) * cw * h;
              cell.wetLevel = r === 0 ? setup.core.wetLevel : setup.core.trickleLevel;
              cell.dryRate = 1 / setup.core.dryHours;
            }
            layout.index[(k * cols + c) * rows + r] = this.cells.length;
            this.cells.push(cell);
          }
        }
      });
      this.linkWall(layout, setup, w, flows);
      this.walls.push(layout);
    });
  }

  linkWall(L, setup, w, flows) {
    const h = this.h, hh = h * h, cw = L.colWidth, core = setup.core;
    for (const side of ['a', 'b', 'cavity']) {
      const lin = side === 'cavity' ? null : setup.lining(side);
      for (let c = 0; c < L.cols; c++) for (let r = 0; r < L.rows; r++) {
        const i = L.cell(side, c, r);
        if (i < 0) continue;
        const e = L.cell(side, c + 1, r);
        const p0 = w.point((c + 0.5) * cw), p1 = w.point((c + 1.5) * cw);
        if (e >= 0 && !this.barriers.some(b => G.cross(p0, p1, b[0], b[1]) !== null)) {
          let k;
          if (lin) k = lin.wickAlong * lin.wickAlong / lin.dryHours / (cw * cw);
          else { const wk = r === 0 ? core.wickPlate : core.wickAlong; k = wk * wk / core.dryHours / (cw * cw); }
          const cls = lin ? CLS.faceAlong : CLS.cavity;
          this.links.push({ from: i, to: e, k0: k, kg: 0, cls }, { from: e, to: i, k0: k, kg: 0, cls });
          if (!lin && r === 0 && core.freePlate) flows.push([i, e, cw], [e, i, cw]);
        }
        const u = L.cell(side, c, r + 1);
        if (u >= 0) {
          let k, g, cls;
          if (lin) { k = lin.wickUp * lin.wickUp / lin.dryHours / hh; g = lin.fallSpeed / h; cls = CLS.faceUp; }
          else { k = core.wickUp * core.wickUp / core.dryHours / hh; g = core.fallSpeed / h; cls = CLS.cavity; }
          this.links.push({ from: i, to: u, k0: k, kg: 0, cls }, { from: u, to: i, k0: k, kg: g, cls });
          flows.push([u, i, 0]);
        }
      }
    }
    ['a', 'b'].forEach((side, k) => {
      const lin = setup.lining(side);
      const dUp = lin.wickUp * lin.wickUp / lin.dryHours;
      for (let c = 0; c < L.cols; c++) for (let r = 0; r < L.rows; r++) {
        const f = L.cell(side, c, r);
        if (f < 0) continue;
        const v = L.cell('cavity', c, r);
        if (v >= 0) {
          const kl = lin.toCavity * dUp / hh;
          this.links.push({ from: f, to: v, k0: kl, kg: 0, cls: CLS.lining }, { from: v, to: f, k0: kl, kg: 0, cls: CLS.lining });
          if (r === 0) {
            const kp = lin.toPlate * 2 * dUp / hh;
            this.links.push({ from: f, to: v, k0: kp, kg: 0, cls: CLS.plate }, { from: v, to: f, k0: kp, kg: 0, cls: CLS.plate });
          }
        }
        if (r !== 0) continue;
        const fl = this.floorBeside(w, this.cells[f].along, side, L.faceRoom[k][c]);
        if (fl === null) continue;
        const kf = lin.toFloor * 2 * Math.min(this.floorD(fl), dUp) / hh;
        this.links.push({ from: f, to: fl, k0: kf, kg: 0, cls: CLS.faceFloor }, { from: fl, to: f, k0: kf, kg: 0, cls: CLS.faceFloor });
        flows.push([f, fl, h]);
        if (v >= 0) {
          const kc = lin.underSkirting * this.floorD(fl) / hh;
          this.links.push({ from: v, to: fl, k0: kc, kg: 0, cls: CLS.cavityFloor }, { from: fl, to: v, k0: kc, kg: 0, cls: CLS.cavityFloor });
          if (setup.core.freePlate && lin.underSkirting > 0) {
            flows.push([v, fl, h + (1 / lin.underSkirting - 1) * UNDER_WALL_OUT]);
            flows.push([fl, v, h + (1 / lin.underSkirting - 1) * UNDER_WALL_IN]);
          }
        }
      }
    });
  }

  floorBeside(w, s, side, room) {
    const base = w.point(s);
    for (const off of [0.5, 1.5, 2.5]) {
      const p = add(base, mul(w.normal, sideSign(side) * off * this.h));
      const c = this.floorCell(p);
      if (c !== null && w.offset(this.cells[c].pos) * sideSign(side) > 0 && (room < 0 || this.cells[c].room === room)) return c;
    }
    return null;
  }

  layoutOf(wi) { return this.walls.find(L => L.wall === wi) || null; }

  wallCell(wi, side, along, height) {
    const L = this.layoutOf(wi);
    if (!L) return null;
    const c0 = Math.min(L.cols - 1, Math.max(0, Math.floor(along / L.colWidth)));
    const r = Math.min(L.rows - 1, Math.max(0, Math.floor(Math.max(0, height) / this.h)));
    for (let d = 0; d < Math.max(1, Math.min(L.cols, 8)); d++) {
      for (const c of d === 0 ? [c0] : [c0 - d, c0 + d]) { const i = L.cell(side, c, r); if (i >= 0) return i; }
    }
    return null;
  }

  cellMatching(other) {
    if (other.surface === 'floor') return this.floorCell(other.pos);
    if (!other.side) return null;
    return this.wallCell(other.wall, other.side, other.along, other.z);
  }

  finish(flows) {
    const n = this.cells.length, links = this.links;
    const countIn = new Array(n + 1).fill(0);
    for (const l of links) countIn[l.to + 1]++;
    for (let i = 0; i < n; i++) countIn[i + 1] += countIn[i];
    this.inStart = countIn;
    const fill = countIn.slice();
    const inLink = new Array(links.length);
    links.forEach((l, e) => { inLink[fill[l.to]++] = e; });
    this.inFrom = Int32Array.from(inLink, e => links[e].from);
    this.inK0 = Float64Array.from(inLink, e => links[e].k0);
    this.inKg = Float64Array.from(inLink, e => links[e].kg);
    this.inClass = Int32Array.from(inLink, e => links[e].cls);
    const countOut = new Array(n + 1).fill(0);
    for (const f of flows) countOut[f[0] + 1]++;
    for (let i = 0; i < n; i++) countOut[i + 1] += countOut[i];
    this.flowStart = countOut;
    this.flowTo = new Int32Array(flows.length);
    this.flowCost = new Float64Array(flows.length);
    const put = countOut.slice();
    for (const f of flows) { this.flowTo[put[f[0]]] = f[1]; this.flowCost[put[f[0]]] = f[2]; put[f[0]]++; }
  }
}

// ---------- solver ----------
const omegaOf = s => s === 'floor' ? 1.85 : s === 'face' ? 1.6 : 1.1;

function conductance(g, params, hours) {
  const n = g.count;
  const scale = new Array(8).fill(1);
  scale[CLS.floor] = params.floorSpread * params.floorSpread;
  scale[CLS.faceUp] = params.rise * params.rise;
  scale[CLS.lining] = params.lining;
  const m = g.inFrom.length;
  const inK = new Float64Array(m), out = new Float64Array(n);
  for (let p = 0; p < m; p++) { const k = g.inK0[p] * scale[g.inClass[p]] + g.inKg[p]; inK[p] = k; out[g.inFrom[p]] += k; }
  const s = hours > 0 ? 1 / hours : 0;
  const denom = new Float64Array(n), om = new Float64Array(n);
  for (let i = 0; i < n; i++) { denom[i] = out[i] + g.cells[i].dryRate + s; om[i] = omegaOf(g.cells[i].surface); }
  return { inK, denom, omega: om };
}

class Heap {
  constructor() { this.items = []; }
  static less(a, b) { return a[0] < b[0] || (a[0] === b[0] && a[1] < b[1]); }
  get peek() { return this.items.length ? this.items[0] : null; }
  push(cost, cell) {
    const it = this.items; it.push([cost, cell]);
    let i = it.length - 1;
    while (i > 0) { const p = (i - 1) >> 1; if (Heap.less(it[i], it[p])) { [it[i], it[p]] = [it[p], it[i]]; i = p; } else break; }
  }
  pop() {
    const it = this.items;
    if (!it.length) return null;
    const top = it[0], last = it.pop();
    if (it.length) {
      it[0] = last;
      let i = 0;
      for (;;) {
        const l = 2 * i + 1, r = l + 1; let m = i;
        if (l < it.length && Heap.less(it[l], it[m])) m = l;
        if (r < it.length && Heap.less(it[r], it[m])) m = r;
        if (m === i) break;
        [it[i], it[m]] = [it[m], it[i]]; i = m;
      }
    }
    return top;
  }
}

// a leak in a wall fades along its run; water spilled on a floor pools more evenly before it fades
const FLOOD_FADE = 0.65, FLOOR_FLOOD_FADE = 0.3;
function flood(g, start, litres, fade) {
  if (start === null || start < 0 || start >= g.count || !(litres > 0)) return [];
  if (fade === undefined) fade = g.cells[start].surface === 'floor' ? FLOOR_FLOOD_FADE : FLOOD_FADE;
  const dist = new Float64Array(g.count).fill(Infinity);
  const done = new Uint8Array(g.count);
  const heap = new Heap();
  dist[start] = 0; heap.push(0, start);
  let left = litres;
  const out = [];
  while (left > 1e-9) {
    const top = heap.pop();
    if (!top) break;
    const d = top[0];
    if (done[top[1]] || d > dist[top[1]]) continue;
    const group = [top[1]]; done[top[1]] = 1;
    while (heap.peek && heap.peek[0] <= d + 1e-9) {
      const nx = heap.pop();
      if (!done[nx[1]] && nx[0] <= dist[nx[1]]) { done[nx[1]] = 1; group.push(nx[1]); }
    }
    let need = 0;
    for (const c of group) need += Math.max(g.cells[c].capacity, 1e-6);
    const frac = Math.min(1, left / need);
    left -= need * frac;
    for (const c of group) out.push([c, g.cells[c].wetLevel * frac, d]);
    for (const c of group) {
      for (let e = g.flowStart[c]; e < g.flowStart[c + 1]; e++) {
        const to = g.flowTo[e], nd = d + g.flowCost[e];
        if (!done[to] && nd < dist[to] - 1e-12) { dist[to] = nd; heap.push(nd, to); }
      }
    }
  }
  // Wettest where the water lands and less wet the further it had to run to get somewhere (along the bottom
  // plate, out across the floor): the falling column below a leak costs nothing, so it stays at full strength,
  // and the far end of the run keeps about a third. The fixed spread then carries on from there.
  const dmax = out.reduce((m, e) => Math.max(m, e[2]), 0);
  return out.map(([c, wet, d]) => [c, dmax > 1e-9 ? wet * (1 - fade * Math.pow(d / dmax, 0.8)) : wet]);
}

function activeCells(g, seeds, reach) {
  const INF = 0x7fffffff;
  const hops = new Int32Array(g.count).fill(INF);
  const queue = [];
  for (const s of seeds) if (s >= 0 && s < g.count && hops[s] !== 0) { hops[s] = 0; queue.push(s); }
  const limit = Math.max(1, Math.trunc(reach / g.h));
  for (let head = 0; head < queue.length; head++) {
    const c = queue[head], hc = hops[c];
    if (hc >= limit) continue;
    for (let p = g.inStart[c]; p < g.inStart[c + 1]; p++) {
      const j = g.inFrom[p];
      if (hops[j] === INF) { hops[j] = hc + 1; queue.push(j); }
    }
  }
  const act = new Uint8Array(g.count);
  for (let i = 0; i < g.count; i++) act[i] = hops[i] !== INF ? 1 : 0;
  return act;
}

function sor(g, k, pin, lo, hi, initial, active, maxIterations, tolerance) {
  const n = g.count;
  const w = initial ? Float64Array.from(initial) : new Float64Array(n);
  const order = [];
  for (let i = 0; i < n; i++) {
    if (pin[i] >= 0) w[i] = Math.min(Math.max(pin[i], lo[i]), hi[i]);
    else if (active[i]) { w[i] = Math.min(Math.max(w[i], lo[i]), hi[i]); order.push(i); }
    else w[i] = Math.min(Math.max(0, lo[i]), hi[i]);
  }
  let degree = 0;
  for (const i of order) degree += g.inStart[i + 1] - g.inStart[i];
  const K = k.inK, F = g.inFrom, D = k.denom, OM = k.omega, S = g.inStart;
  let iterations = 0;
  for (let it = 0; it < maxIterations; it++) {
    let maxDelta = 0;
    for (let oi = 0; oi < order.length; oi++) {
      const i = order[oi];
      let acc = 0;
      for (let p = S[i], end = S[i + 1]; p < end; p++) acc += K[p] * w[F[p]];
      const old = w[i];
      let v = old + OM[i] * (acc / D[i] - old);
      if (v < lo[i]) v = lo[i];
      if (v > hi[i]) v = hi[i];
      const d = Math.abs(v - old);
      if (d > maxDelta) maxDelta = d;
      w[i] = v;
    }
    iterations = it + 1;
    if (maxDelta < tolerance) break;
  }
  return { w, iterations, work: iterations * degree };
}

// ---------- locations ----------
function roomIndexOf(inp, p) {
  let best = -1, bestArea = Infinity;
  inp.rooms.forEach((r, k) => { if (G.inside(p, r.polygon)) { const a = G.area(r.polygon); if (a < bestArea) { best = k; bestArea = a; } } });
  return best;
}
function roomSide(inp, w, along) {
  const p = w.point(along);
  const a = roomIndexOf(inp, add(p, mul(w.normal, 0.15))) >= 0;
  const b = roomIndexOf(inp, sub(p, mul(w.normal, 0.15))) >= 0;
  if (a && !b) return 'a';
  if (b && !a) return 'b';
  return null;
}
function locCell(loc, g) {
  if (loc.surface === 'floor') {
    const c = g.nearestFloorCell(loc.pos, 0.5, loc.room >= 0 ? loc.room : null);
    return c !== null ? c : g.nearestFloorCell(loc.pos, 0.5);
  }
  return g.wallCell(loc.wall, loc.side || 'cavity', loc.along, loc.height);
}
function locDistance(loc, c) {
  if (loc.surface === 'floor') {
    if (c.surface !== 'floor' || (loc.room >= 0 && c.room !== loc.room)) return null;
    return len(sub(c.pos, loc.pos));
  }
  if (c.surface !== loc.surface || c.wall !== loc.wall || c.side !== loc.side) return null;
  const da = c.along - loc.along, dz = c.z - loc.height;
  return Math.sqrt(da * da + dz * dz);
}
function readingLocation(inp, r) {
  const mat = r.material.toLowerCase();
  const onFloor = mat === 'floor' || mat.startsWith('floor');
  const wi = r.wallId ? inp.walls.findIndex(w => w.id === r.wallId) : -1;
  if (!onFloor && wi >= 0) {
    const w = inp.walls[wi];
    const along = clamp(w.along(r.pos), 0, w.length);
    let side = r.side;
    if (!side && r.cam) { const o = w.offset(r.cam); if (Math.abs(o) > 0.02) side = o > 0 ? 'a' : 'b'; }
    if (!side) side = roomSide(inp, w, along) || 'a';
    const height = r.height !== null ? r.height : (mat.includes('skirting') ? 0.05 : 0.3);
    const surface = side === 'cavity' ? 'cavity' : 'face';
    const probe = add(w.point(along), mul(w.normal, sideSign(side) * 0.15));
    return { surface, wall: wi, side, along, height, pos: w.point(along), room: surface === 'face' ? roomIndexOf(inp, probe) : -1 };
  }
  return { surface: 'floor', wall: -1, side: null, along: 0, height: 0, pos: r.pos, room: roomIndexOf(inp, r.pos) };
}
const faceSide = s => s === 'cavity' ? null : s;
function sourceLocation(inp, s, profile) {
  let placement = profile.placement;
  if (s.onFloor) placement = 'floor';
  // A leak in or on a wall usually wets both sides of it, so a wall leak goes into the cavity and the readings on
  // each side decide how much that side got. A face side only holds when the scoper set it in the source sheet, or
  // for water that runs down one face (roof, window). A side saved with the mark says where it was seen from.
  const wallMounted = !!s.wallId && !s.onFloor && (s.height === null || s.height > 0.08);
  if (wallMounted && placement === 'floor' && s.type === 'unknown') placement = 'cavity';
  if (s.side === 'cavity') placement = 'cavity';
  else if (s.side && (s.sideFixed || placement === 'face')) placement = 'face';
  const wi = s.wallId ? inp.walls.findIndex(w => w.id === s.wallId) : -1;
  if (wi >= 0 && placement !== 'floor') {
    const w = inp.walls[wi];
    const along = clamp(w.along(s.pos), 0, w.length);
    const height = Math.min(s.height !== null ? s.height : (placement === 'face' ? 1.0 : 0.9), inp.options.maxWallHeight - 0.05);
    if (placement === 'cavity') return { surface: 'cavity', wall: wi, side: 'cavity', along, height, pos: w.point(along), room: -1 };
    const side = faceSide(s.side) || roomSide(inp, w, along) || 'a';
    return { surface: 'face', wall: wi, side, along, height, pos: w.point(along), room: -1 };
  }
  let p = s.pos;
  if (wi >= 0) {
    const w = inp.walls[wi];
    const along = clamp(w.along(s.pos), 0, w.length);
    const side = faceSide(s.side) || roomSide(inp, w, along) || 'a';
    p = add(w.point(along), mul(w.normal, sideSign(side) * 0.2));
  }
  return { surface: 'floor', wall: -1, side: null, along: 0, height: 0, pos: p, room: roomIndexOf(inp, p) };
}
function resolveSources(inp) {
  return inp.sources.map(s0 => {
    const s = Object.assign({}, s0);
    for (const t of inp.tweaks) {
      if (t.kind !== 'source' || t.sourceId !== s.id) continue;
      if (t.intensity !== null) { s.intensity = t.intensity; s.intensityFixed = true; }
      if (t.sourceType && SOURCE_TYPES.includes(t.sourceType)) s.type = t.sourceType;
      if (t.placement) {
        const p = t.placement.toLowerCase();
        if (p === 'floor') { s.onFloor = true; s.side = null; }
        else if (p === 'a' || p === 'b' || p === 'cavity') { s.side = p; s.onFloor = false; s.sideFixed = true; }
      }
    }
    const prof = PROFILES[s.type];
    return { source: s, profile: prof, loc: sourceLocation(inp, s, prof), litres: prof.litres * s.intensity };
  });
}

// ---------- constraints ----------
function interpolate(points, x) {
  if (!points.length) return 0;
  const first = points[0], last = points[points.length - 1];
  if (x <= first[0]) return first[1];
  if (x >= last[0]) return last[1];
  for (let i = 1; i < points.length; i++) if (x <= points[i][0]) {
    const a = points[i - 1], b = points[i];
    const t = b[0] - a[0] > 1e-9 ? (x - a[0]) / (b[0] - a[0]) : 0;
    return a[1] + (b[1] - a[1]) * t;
  }
  return last[1];
}
function scoperLocation(inp, t, p) {
  const surface = t.surface ? t.surface : (!t.wallId ? 'floor' : (t.side === 'cavity' ? 'cavity' : 'face'));
  if (surface === 'floor') return { surface: 'floor', wall: -1, side: null, along: 0, height: 0, pos: p, room: roomIndexOf(inp, p) };
  const wi = t.wallId ? inp.walls.findIndex(w => w.id === t.wallId) : -1;
  if (wi < 0) return null;
  const w = inp.walls[wi];
  const side = surface === 'cavity' ? 'cavity' : (t.side || 'a');
  return { surface, wall: wi, side, along: p[0], height: p[1], pos: w.point(p[0]), room: -1 };
}
function constraints(inp, scale) {
  const out = [];
  const wd = DAMP, ww = WET;
  const C = (loc, lo, hi, target, o) => Object.assign({ loc, lo, hi, target, tol: 0.06, weight: 1, origin: null, region: { kind: 'point' }, useInFit: true }, o);
  inp.readings.forEach((r, i) => {
    const loc = readingLocation(inp, r);
    // The model covers the bottom maxWallHeight of a wall. A reading above it is shown on the
    // plan and the elevation but is not put into the model (it would land on the top row).
    if (loc.surface !== 'floor' && loc.height > inp.options.maxWallHeight + 0.05) return;
    if (r.kind === 'reading') {
      if (r.value === null) return;
      const w = scale.wetness(r.value);
      const st = scale.stateOfValue(r.value);
      if (st === 'wet') out.push(C(loc, Math.max(ww, w - 0.05), Math.min(1, w + 0.05), w, { origin: { reading: i } }));
      else if (st === 'damp') out.push(C(loc, Math.max(wd, w - 0.05), Math.min(ww - 0.005, w + 0.05), w, { origin: { reading: i } }));
      else out.push(C(loc, 0, wd - 0.03, null, { origin: { reading: i } }));
    } else {
      if (loc.surface === 'floor') return;
      out.push(C(loc, wd, wd + 0.1, wd + 0.03, { tol: 0.03, weight: 2, origin: { boundary: i } }));
      const below = Object.assign({}, loc, { height: loc.height - 0.12 });
      if (below.height >= 0.05) out.push(C(below, wd + 0.02, 1, null, { weight: 1, origin: { boundary: i } }));
      const above = Object.assign({}, loc, { height: loc.height + 0.15 });
      if (above.height < inp.options.maxWallHeight) out.push(C(above, 0, wd - 0.03, null, { weight: 1, origin: { boundary: i } }));
    }
  });
  inp.tweaks.forEach((t, ti) => {
    if (t.kind === 'brush') {
      if (!t.state) return;
      const [lo, hi] = t.state === 'wet' ? [0.55, 1] : t.state === 'damp' ? [0.22, 0.38] : [0, 0.05];
      for (const p of t.points) {
        const loc = scoperLocation(inp, t, p);
        if (!loc) continue;
        out.push(C(loc, lo, hi, null, { weight: 3, origin: { scoper: ti }, region: { kind: 'disc', r: Math.max(0.05, t.radius) } }));
      }
    } else if (t.kind === 'tideLine') {
      const wi = t.wallId ? inp.walls.findIndex(w => w.id === t.wallId) : -1;
      if (wi < 0 || !t.points.length) return;
      const side = t.side || 'a';
      const ps = t.points.slice().sort((a, b) => a[0] - b[0]);
      const maxH = inp.options.maxWallHeight;
      let s = ps[0][0];
      const end = ps[ps.length - 1][0];
      do {
        const hl = interpolate(ps, s);
        const base = { surface: side === 'cavity' ? 'cavity' : 'face', wall: wi, side, along: s, height: 0, pos: inp.walls[wi].point(s), room: -1 };
        let z = 0.05, first = true;
        while (z < hl - 0.08) {
          out.push(C(Object.assign({}, base, { height: z }), wd + 0.02, 1, null, { weight: 2, origin: { scoper: ti }, region: { kind: 'disc', r: 0.12 },
            useInFit: first || z + 0.2 >= hl - 0.08 }));
          first = false; z += 0.2;
        }
        z = hl + 0.1; first = true;
        while (z < maxH) {
          out.push(C(Object.assign({}, base, { height: z }), 0, wd - 0.02, null, { weight: 2, origin: { scoper: ti }, region: { kind: 'disc', r: 0.12 }, useInFit: first }));
          first = false; z += 0.2;
        }
        s += 0.2;
      } while (s <= end + 1e-9);
    } else if (t.kind === 'floorOutline') {
      if (t.points.length < 3) return;
      const poly = t.points;
      const c = mul(poly.reduce((a, p) => add(a, p), [0, 0]), 1 / poly.length);
      const fl = p => ({ surface: 'floor', wall: -1, side: null, along: 0, height: 0, pos: p, room: -1 });
      out.push(C(fl(c), wd + 0.02, 1, null, { weight: 2, origin: { scoper: ti }, region: { kind: 'inside', poly }, useInFit: false }));
      out.push(C(fl(c), 0, wd - 0.02, null, { weight: 2, origin: { scoper: ti }, region: { kind: 'band', poly, width: 0.4 }, useInFit: false }));
      const ccw = G.signedArea(poly) > 0;
      for (let k = 0; k < poly.length; k++) {
        const a = poly[k], b = poly[(k + 1) % poly.length];
        const m = mul(add(a, b), 0.5), d = sub(b, a), l = len(d);
        if (l <= 0.05) continue;
        let inward = mul([-d[1], d[0]], 1 / l);
        if (!ccw) inward = mul(inward, -1);
        const pin = add(m, mul(inward, 0.15)), pout = sub(m, mul(inward, 0.15));
        out.push(C(Object.assign(fl(pin), { room: roomIndexOf(inp, pin) }), wd + 0.02, 1, null, { weight: 2, origin: { scoper: ti } }));
        out.push(C(Object.assign(fl(pout), { room: roomIndexOf(inp, pout) }), 0, wd - 0.02, null, { weight: 2, origin: { scoper: ti } }));
      }
    }
  });
  for (const c of out) c.isScoper = !!(c.origin && 'scoper' in c.origin);
  return out;
}
function violation(c, w) {
  if (c.target !== null) return Math.max(0, Math.abs(w - c.target) - c.tol);
  return Math.max(0, c.lo - w) + Math.max(0, w - c.hi);
}

// ---------- evaluation ----------
function pins(g, startCells, volumes, extra) {
  const pin = new Float64Array(g.count).fill(-1);
  startCells.forEach((c, k) => {
    if (c === null || c === undefined) return;
    for (const [cell, wet] of flood(g, c, volumes[k])) if (wet > pin[cell]) pin[cell] = wet;
  });
  for (const [c, litres] of extra || []) for (const [cell, wet] of flood(g, c, litres)) if (wet > pin[cell]) pin[cell] = wet;
  return pin;
}
function evaluate(P, params, volumes, prior, warm, iterations, extra) {
  const g = P.grid;
  const k = conductance(g, params, P.hours);
  const pin = pins(g, P.startCells, volumes, extra);
  const seeds = [];
  for (let i = 0; i < g.count; i++) if (pin[i] >= 0) seeds.push(i);
  const lo = new Float64Array(g.count), hi = new Float64Array(g.count).fill(1);
  const act = activeCells(g, seeds, P.reach);
  const r = sor(g, k, pin, lo, hi, warm, act, iterations, 5e-4);
  let misfit = 0;
  P.constraints.forEach((c, i) => {
    if (!c.useInFit) return;
    const cell = P.constraintCells[i];
    if (cell === null) return;
    const v = violation(c, r.w[cell]);
    misfit += c.weight * v * v;
  });
  return { w: r.w, objective: misfit + prior, misfit, iterations: r.iterations, work: r.work };
}

// ---------- run (MoistModel.run) ----------
function run(inp) {
  const t0 = Date.now();
  const opt = inp.options;
  const refs = inp.readings.filter(r => r.reference && r.kind === 'reading' && r.value !== null).map(r => r.value);
  const scale = makeScale(inp.thresholds, refs);
  const sources = resolveSources(inp);
  const cons = constraints(inp, scale);
  const hours = opt.hoursSinceEvent != null ? opt.hoursSinceEvent : (sources.length ? Math.max(...sources.map(s => s.profile.hours)) : 72);

  const names = [], theta = [], theta0 = [], sigma = [], lower = [], upper = [];
  for (const s of sources) {
    if (s.source.intensityFixed || !s.loc) continue;
    const l = Math.log(Math.max(1e-3, s.litres));
    names.push('vol:' + s.source.id); theta.push(l); theta0.push(l); sigma.push(1.5); lower.push(l - Math.log(10)); upper.push(l + Math.log(10));
  }
  const onFloor = cons.some(c => c.useInFit && c.loc.surface === 'floor');
  const onWall = cons.some(c => c.useInFit && c.loc.surface !== 'floor');
  for (const n of ['floor', 'rise', 'lining']) {
    if (!(n === 'floor' ? onFloor || onWall : onWall)) continue;
    names.push(n); theta.push(0); theta0.push(0); sigma.push(n === 'lining' ? 0.8 : 0.5);
    lower.push(Math.log(0.4)); upper.push(Math.log(2.5));
  }
  const decode = th => {
    const p = { floorSpread: 1, rise: 1, lining: 1, volumes: {} };
    const vols = sources.map(s => s.litres);
    names.forEach((n, i) => {
      if (n.startsWith('vol:')) { const k = sources.findIndex(s => s.source.id === n.slice(4)); if (k >= 0) vols[k] = Math.exp(th[i]); }
      else if (n === 'floor') p.floorSpread = Math.exp(th[i]);
      else if (n === 'rise') p.rise = Math.exp(th[i]);
      else if (n === 'lining') p.lining = Math.exp(th[i]);
    });
    sources.forEach((s, k) => { p.volumes[s.source.id] = vols[k]; });
    return [p, vols];
  };
  const prior = th => { let s = 0; for (let i = 0; i < th.length; i++) { const d = (th[i] - theta0[i]) / sigma[i]; s += d * d; } return 0.005 * s; };

  const gC = new Grid(inp, Math.max(opt.fitCellSize, opt.cellSize));
  const PC = { grid: gC, sources, startCells: sources.map(s => s.loc ? locCell(s.loc, gC) : null),
    constraintCells: cons.map(c => locCell(c.loc, gC)), constraints: cons, hours, reach: opt.reach };
  let [params, vols] = decode(theta);
  let best = evaluate(PC, params, vols, prior(theta), null, opt.fitIterations * 2);
  const before = best.objective;
  let evals = 1, work = best.work;
  let th = theta.slice();
  const fitWanted = opt.fit && sources.length > 0 && cons.some(c => c.useInFit);
  if (fitWanted && best.misfit > 1e-4) {
    const steps = [0.8, 0.4, 0.2];
    outer: for (let si = 0; si < steps.length; si++) {
      const step = steps[si];
      for (let pass = 0; pass < (si < 2 ? 2 : 1); pass++) {
        let improved = false;
        for (let k = 0; k < th.length; k++) {
          for (const dir of [1, -1]) {
            const t = th.slice();
            t[k] = Math.min(Math.max(th[k] + dir * step, lower[k]), upper[k]);
            if (t[k] === th[k]) continue;
            const [p, v] = decode(t);
            const e = evaluate(PC, p, v, prior(t), best.w, opt.fitIterations);
            evals++; work += e.work;
            if (e.objective < best.objective - 1e-7) { th = t; best = e; improved = true; break; }
          }
        }
        if (!improved || best.misfit < 1e-4) break;
      }
      if (best.misfit < 1e-4) break outer;
    }
    [params, vols] = decode(th);
  }
  const atBounds = names.filter((n, i) => th[i] <= lower[i] + 1e-9 || th[i] >= upper[i] - 1e-9);

  const checks = [], unexplained = [];
  cons.forEach((c, ci) => {
    if (!c.origin || !('reading' in c.origin)) return;
    const r = inp.readings[c.origin.reading];
    if (r.value === null) return;
    const cell = PC.constraintCells[ci];
    const w = cell !== null ? best.w[cell] : 0;
    const st = scale.stateOfValue(r.value), wm = scale.wetness(r.value);
    const ok = st === 'dry' ? w < DAMP + 0.02 : st === 'damp' ? w >= DAMP - 0.08 : (w >= WET - 0.1 || w >= wm - 0.15);
    checks.push({ readingId: r.id, n: r.n, measured: st, measuredWetness: wm, physics: w, explained: ok });
    if (!ok && st !== 'dry') unexplained.push(ci);
  });
  const hints = secondSources(inp, PC, best, params, vols, unexplained, sources);
  const aboveBand = inp.readings.filter(r => { const l = readingLocation(inp, r); return l.surface !== 'floor' && l.height > opt.maxWallHeight + 0.05; }).map(r => r.id);

  const g = opt.fitCellSize > opt.cellSize + 1e-9 ? new Grid(inp, opt.cellSize) : gC;
  const kF = conductance(g, params, hours);
  const startF = sources.map(s => s.loc ? locCell(s.loc, g) : null);
  const pin = pins(g, startF, vols);
  const lo = new Float64Array(g.count), hi = new Float64Array(g.count).fill(1);
  const prov = new Array(g.count).fill('estimated');
  const seeds = [];
  for (let i = 0; i < g.count; i++) if (pin[i] >= 0) seeds.push(i);
  const readingCells = [];
  // Readings are not pinned in the physics solve (a pinned wet cell would act as a little source of its own and
  // leave a blob round the pin); the physics is fitted, then warped to agree with them, then each reading's own
  // spot is set to what it read.
  const rLo = new Float64Array(g.count), rHi = new Float64Array(g.count).fill(1);
  cons.forEach((c, ci) => {
    if (c.isScoper) return;
    const cell = locCell(c.loc, g);
    if (cell === null) return;
    rLo[cell] = Math.max(rLo[cell], c.lo);
    rHi[cell] = Math.max(rLo[cell], Math.min(rHi[cell], c.hi));
    readingCells.push([ci, cell]);
    seeds.push(cell);
  });
  const scoperCells = applyScoper(g, cons, lo, hi, prov);
  seeds.push(...scoperCells);
  let initial = new Float64Array(g.count);
  if (g !== gC) { for (let i = 0; i < g.count; i++) { const c = gC.cellMatching(g.cells[i]); if (c !== null) initial[i] = best.w[c]; } }
  else initial = best.w;
  const act = activeCells(g, seeds, opt.reach);
  const solved = sor(g, kF, pin, lo, hi, initial, act, opt.maxIterations, 5e-4);
  const w = solved.w;
  // Readings correct the physics around them, not just at them: each reading's residual (what the physics
  // got wrong there) is spread over the same surface, fading with distance (docs/MOISTURE.md, "Readings
  // correct their surroundings"). A dry reading in the middle of a room dries the room around it; a wet one
  // far from the source wets its neighbourhood. The surface is walked through its own links, so a
  // correction never crosses a wall.
  if (opt.residualLength > 0) correctResiduals(g, cons, readingCells, w, lo, hi, opt.residualLength, initial);
  if (opt.warpLength > 0) warpFloor(g, inp, cons, readingCells, startF, w, lo, hi, opt.warpLength);
  for (const [, cell] of readingCells) { lo[cell] = Math.max(lo[cell], rLo[cell]); hi[cell] = Math.max(lo[cell], Math.min(hi[cell], rHi[cell])); }
  for (const i of scoperCells) { /* the scoper's marks win over readings */ }
  const R = Math.max(0.05, opt.readingRadius);
  for (const [ci] of readingCells) {
    const c = cons[ci];
    // floors: the warp has already shaped the floor round a reading, so only its own spot is pulled in
    const radius = 'boundary' in c.origin ? Math.min(R, 0.2) : c.loc.surface === 'floor' && opt.warpLength > 0 ? Math.min(R, opt.floorReadingRadius) : R;
    for (let i = 0; i < g.count; i++) {
      const d = locDistance(c.loc, g.cells[i]);
      if (d === null || d > radius) continue;
      const x = d / radius;
      const f = 1 - x * x * (3 - 2 * x);
      const target = Math.min(Math.max(w[i], c.lo), c.hi);
      w[i] += f * (target - w[i]);
      if (prov[i] !== 'scoper') prov[i] = 'measured';
    }
  }
  for (const [, cell] of readingCells) {
    w[cell] = Math.min(Math.max(w[cell], lo[cell]), hi[cell]);
    if (prov[cell] !== 'scoper') prov[cell] = 'measured';
  }
  for (const i of scoperCells) w[i] = Math.min(Math.max(w[i], lo[i]), hi[i]);

  return { input: inp, grid: g, wetness: w, provenance: prov, scale, params, hours, sources,
    fit: { fitted: fitWanted, objectiveBefore: before, objective: best.objective, evaluations: evals, checks, atBounds },
    hints, secondSourceLikely: hints.some(h => !h.nearSource), aboveBand, constraints: cons, iterations: solved.iterations,
    work: work + solved.work, ms: Date.now() - t0 };
}

/** Readings reshape the spread instead of sitting on it as blobs (docs/MOISTURE.md, "Readings reshape the
 *  spread"). The physics gives, for every floor cell, how far the water had to travel to get there (D: the path
 *  from the source through the wall, under the skirting, across the floor and through doorways) and a profile
 *  P(D): how wet the floor is that far from the source. Each reading near the floor (floor readings, wall
 *  readings in the bottom 0.35 m) says how far the water really got in its direction: a wet reading where the
 *  physics is dry stretches the spread out to it, a dry reading where the physics is wet pulls it back. The
 *  stretch s blends between readings over the floor (fading over `L` metres, walked through the floor so it
 *  never crosses a wall) and the floor takes P(D / s), keeping the physics' own texture (coverings, doorways).
 *  So a wet reading wets the way from the source to it, and the floor beyond a dry reading is dry. */
function warpFloor(g, inp, cons, readingCells, starts, w, lo, hi, L) {
  const n = g.count, D = new Float64Array(n).fill(Infinity);
  const P3 = i => { const c = g.cells[i]; return [c.pos[0], c.pos[1], c.surface === 'floor' ? 0 : c.z]; };
  const heap = new Heap();
  for (const s of starts) if (s !== null && s !== undefined) { D[s] = 0; heap.push(0, s); }
  if (!heap.items.length) return;
  for (let it = heap.pop(); it; it = heap.pop()) {
    const [d, i] = it;
    if (d > D[i] + 1e-12) continue;
    const pi = P3(i);
    for (let q = g.inStart[i]; q < g.inStart[i + 1]; q++) {
      const j = g.inFrom[q], pj = P3(j);
      const nd = d + Math.hypot(pi[0] - pj[0], pi[1] - pj[1], pi[2] - pj[2]);
      if (nd < D[j] - 1e-12) { D[j] = nd; heap.push(nd, j); }
    }
  }
  // the physics' profile with distance on the floor, never rising further out
  const bin = 0.1, nb = 120, sum = new Float64Array(nb), cnt = new Float64Array(nb);
  for (let i = 0; i < n; i++) {
    if (g.cells[i].surface !== 'floor' || !isFinite(D[i])) continue;
    const b = Math.min(nb - 1, Math.floor(D[i] / bin)); sum[b] += w[i]; cnt[b]++;
  }
  const prof = new Float64Array(nb);
  let last = 1;
  let maxB = 0; for (let b = 0; b < nb; b++) if (cnt[b]) maxB = b;
  for (let b = 0; b < nb; b++) { const v = b > maxB ? 0 : cnt[b] ? sum[b] / cnt[b] : last; last = Math.min(last, v); prof[b] = last; }
  const P = d => { const x = d / bin - 0.5; if (x <= 0) return prof[0]; const b = Math.floor(x); if (b >= nb - 1) return prof[nb - 1]; return prof[b] + (prof[b + 1] - prof[b]) * (x - b); };
  const Pinv_ = v => {          // the distance where the profile falls to v
    if (v >= prof[0]) return 0.05;
    for (let b = 0; b < nb - 1; b++) if (prof[b + 1] <= v) { const t = (prof[b] - v) / Math.max(1e-9, prof[b] - prof[b + 1]); return (b + 0.5 + t) * bin; }
    return null;               // never that dry within reach: the physics' wet edge
  };
  // the physics' wet edge: how far from the source the floor stays at least damp
  const edgeP = (() => { for (let b = 0; b < nb; b++) if (prof[b] < DAMP) return Math.max(0.1, b * bin); return (maxB + 1) * bin; })();
  // readings near the floor: their floor cell, and where they say the wet edge is in their direction
  const pts = [];
  for (const [ci, cell] of readingCells) {
    const c = cons[ci];
    if (!c.origin || !('reading' in c.origin)) continue;
    let fc = null;
    const cc = g.cells[cell];
    if (cc.surface === 'floor') fc = cell;
    else if (cc.surface === 'face' && cc.z <= 0.35) {
      const wl = inp.walls[cc.wall];
      fc = g.nearestFloorCell(add(cc.pos, mul(wl.normal, sideSign(cc.side) * (0.5 * g.h + 0.06))), 0.3);
    }
    if (fc === null || !isFinite(D[fc]) || D[fc] < 0.05) continue;
    const v = c.target !== null ? Math.min(Math.max(c.target, c.lo), c.hi) : 0;
    const Di = D[fc];
    let sI = 1;
    if (v < DAMP) { if (Di * 0.9 < edgeP) sI = Di * 0.9 / edgeP; }          // dry: the water stopped short of it
    else { const want = Di + (v >= WET ? 0.6 : 0.25); if (want > edgeP) sI = want / edgeP; }   // wet: it got at least this far
    pts.push({ fc, logS: Math.log(Math.min(5, Math.max(0.1, sI))) });
  }
  if (!pts.length) return;
  // blend the stretch round the source by direction, fading with distance over the floor from the reading
  const src = starts.find(x => x !== null && x !== undefined);
  const o = g.cells[src].pos;
  const ang = q => Math.atan2(q[1] - o[1], q[0] - o[0]);
  const sumK = new Float64Array(n), sumKS = new Float64Array(n);
  const cut = 3 * L;
  pts.forEach(pt => {
    const a0 = ang(g.cells[pt.fc].pos), dist = new Float64Array(n).fill(Infinity), hp = new Heap();
    dist[pt.fc] = 0; hp.push(0, pt.fc);
    for (let it = hp.pop(); it; it = hp.pop()) {
      const [d, i] = it;
      if (d > dist[i] + 1e-12) continue;
      let da = Math.abs(ang(g.cells[i].pos) - a0); if (da > Math.PI) da = 2 * Math.PI - da;
      const near = len(sub(g.cells[i].pos, o)) < 0.6 ? 0 : da;      // right by the source every direction is the same
      const kk = Math.exp(-(near / 0.6) * (near / 0.6)) * Math.exp(-(d / (2 * L)) * (d / (2 * L)));
      sumK[i] += kk; sumKS[i] += kk * pt.logS;
      for (let q = g.inStart[i]; q < g.inStart[i + 1]; q++) {
        const j = g.inFrom[q];
        if (g.cells[j].surface !== 'floor') continue;
        const nd = d + len(sub(g.cells[j].pos, g.cells[i].pos));
        if (nd > cut || nd >= dist[j] - 1e-12) continue;
        dist[j] = nd; hp.push(nd, j);
      }
    }
  });
  const prior = 0.15;
  for (let i = 0; i < n; i++) {
    if (g.cells[i].surface !== 'floor' || !(sumK[i] > 1e-6) || !isFinite(D[i])) continue;
    const sX = Math.exp(sumKS[i] / (sumK[i] + prior));
    const here = P(D[i]), there = P(D[i] / sX);
    const v = here > 0.03 ? w[i] * there / here : there;
    w[i] = Math.min(Math.max(Math.min(1, v), lo[i]), hi[i]);
    if (globalThis.__dbgWarp) globalThis.__dbgWarp(i, D[i], sX, here, there, w[i]);
  }
  if (globalThis.__dbgWarp) globalThis.__dbgWarp(-1, maxB, pts.map(p => Math.exp(p.logS)), prof.slice(0, 50).join(','));
}
/** Floor readings take over the floor around them: each floor cell blends the readings' values (Gaussian
 *  weights, length L, walked through the floor's own links so nothing crosses a wall) with the physics, the
 *  readings' share being their coverage 1 - prod(1 - g_k). Next to a reading the reading rules; half a metre
 *  away it still dominates; two metres away the physics is left as it was. Wall faces keep their physics
 *  (capillary rise makes them steep up the wall) and the local pull below. */
function correctResiduals(g, cons, readingCells, w, lo, hi, L, free) {
  const n = g.count;
  const sumG = new Float64Array(n), sumGV = new Float64Array(n), miss = new Float64Array(n).fill(1);
  const cut = 2.5 * L;
  const seen = new Int32Array(n).fill(-1);
  const phys = Float64Array.from(w);
  readingCells.forEach(([ci, cell], k) => {
    const c = cons[ci];
    if (!c.origin || !('reading' in c.origin) || g.cells[cell].surface !== 'floor') return;
    // what the physics alone says here: the solve pinned the reading's own cell, so ask the unpinned fit
    const here = Math.max(phys[cell], free ? free[cell] : 0);
    const v = c.target !== null ? Math.min(Math.max(c.target, c.lo), c.hi) : Math.min(Math.max(here, c.lo), c.hi);
    const p0 = g.cells[cell].pos;
    const queue = [cell];
    seen[cell] = k;
    for (let head = 0; head < queue.length; head++) {
      const i = queue[head], p = g.cells[i].pos;
      const d = Math.hypot(p[0] - p0[0], p[1] - p0[1]);
      const gk = Math.exp(-(d / L) * (d / L));
      // a reading drier than the model scales the model down around it (so the floor beyond it dries too);
      // a reading wetter than the model pulls towards its own value
      const vi = here > v && here > 1e-6 ? phys[i] * (v / here) : v;
      sumG[i] += gk; sumGV[i] += gk * vi; miss[i] *= 1 - gk;
      for (let q = g.inStart[i]; q < g.inStart[i + 1]; q++) {
        const j = g.inFrom[q];
        if (seen[j] === k || g.cells[j].surface !== 'floor') continue;
        const pj = g.cells[j].pos;
        if (Math.hypot(pj[0] - p0[0], pj[1] - p0[1]) > cut) continue;
        seen[j] = k; queue.push(j);
      }
    }
  });
  for (let i = 0; i < n; i++) {
    if (!(sumG[i] > 1e-6)) continue;
    const a = 1 - miss[i];
    w[i] = Math.min(Math.max(a * (sumGV[i] / sumG[i]) + (1 - a) * phys[i], lo[i]), hi[i]);
  }
}
function applyScoper(g, cons, lo, hi, prov) {
  const touched = new Uint8Array(g.count);
  for (const c of cons) {
    if (!c.isScoper) continue;
    let cells = [];
    const R = c.region;
    if (R.kind === 'point') { const i = locCell(c.loc, g); if (i !== null) cells = [i]; }
    else if (R.kind === 'disc') {
      for (let i = 0; i < g.count; i++) { const d = locDistance(c.loc, g.cells[i]); if (d !== null && d <= R.r) cells.push(i); }
      if (!cells.length) { const i = locCell(c.loc, g); if (i !== null) cells = [i]; }
    } else if (R.kind === 'inside') {
      for (let i = 0; i < g.count; i++) if (g.cells[i].surface === 'floor' && G.inside(g.cells[i].pos, R.poly)) cells.push(i);
    } else if (R.kind === 'band') {
      for (let i = 0; i < g.count; i++) if (g.cells[i].surface === 'floor' && !G.inside(g.cells[i].pos, R.poly) &&
        G.distanceToPolygonEdge(g.cells[i].pos, R.poly) <= R.width) cells.push(i);
    }
    for (const i of cells) { lo[i] = c.lo; hi[i] = c.hi; prov[i] = 'scoper'; touched[i] = 1; }
  }
  const out = [];
  for (let i = 0; i < g.count; i++) if (touched[i]) out.push(i);
  return out;
}

/** True when `loc` is within 1 m of a marked source on the same wall (either face or inside it), or on the same floor. */
function nearMarkedSource(loc, sources) {
  return sources.some(s => {
    const l = s.loc;
    if (!l) return false;
    if (loc.wall >= 0 && l.wall === loc.wall) return Math.hypot(l.along - loc.along, l.height - loc.height) <= 1.0;
    return len(sub(l.pos, loc.pos)) <= 1.0;
  });
}
function secondSources(inp, P, best, params, volumes, unexplained, sources) {
  if (!unexplained.length) return [];
  const val = c => ('reading' in c.origin) ? (inp.readings[c.origin.reading].value || 0) : 0;
  const sorted = unexplained.slice().sort((a, b) => { const va = val(P.constraints[a]), vb = val(P.constraints[b]); return va !== vb ? vb - va : a - b; });
  const clusters = [];
  for (const ci of sorted) {
    const p = P.constraints[ci].loc.pos;
    const k = clusters.findIndex(cl => len(sub(P.constraints[cl[0]].loc.pos, p)) <= 1.5);
    if (k >= 0) clusters[k].push(ci); else clusters.push([ci]);
  }
  const hints = [];
  const base = best.misfit;
  for (const cluster of clusters.slice(0, 3)) {
    const seed = P.constraints[cluster[0]].loc;
    const loc = Object.assign({}, seed);
    if (seed.surface === 'face') { loc.surface = 'cavity'; loc.side = 'cavity'; loc.height = Math.min(seed.height + 0.3, inp.options.maxWallHeight - 0.05); }
    let improvement = 0;
    const cell = locCell(loc, P.grid);
    if (cell !== null && base > 1e-9) {
      let bestMisfit = base;
      for (const litres of [0.5, 2.0, 8.0, 32.0]) {
        const e = evaluate(P, params, volumes, 0, best.w, inp.options.fitIterations, [[cell, litres]]);
        bestMisfit = Math.min(bestMisfit, e.misfit);
      }
      improvement = clamp((base - bestMisfit) / base, 0, 1);
    }
    const ids = [], names = [];
    for (const ci of cluster) {
      const o = P.constraints[ci].origin;
      if ('reading' in o) { const r = inp.readings[o.reading]; ids.push(r.id); names.push(r.n !== null ? String(r.n) : r.id); }
    }
    const ri = seed.room;
    const roomName = ri >= 0 ? (inp.rooms[ri].name || inp.rooms[ri].id) : null;
    let where = roomName ? 'in the ' + roomName : 'nearby';
    let wallId = null, along = null, height = null;
    if (seed.wall >= 0) {
      const w = inp.walls[seed.wall];
      wallId = w.id; along = loc.along; height = loc.height;
      // name the wall by the rooms either side of it, as the scoper sees it
      const nm = k => k >= 0 ? (inp.rooms[k].name || inp.rooms[k].id) : null;
      const ra = nm(roomIndexOf(inp, add(w.point(loc.along), mul(w.normal, 0.15)))), rb = nm(roomIndexOf(inp, sub(w.point(loc.along), mul(w.normal, 0.15))));
      const wallName = ra && rb && ra !== rb ? `the wall between ${ra} and ${rb}` : `the ${ra || rb || roomName || ''} wall`.replace('the  wall', 'the wall');
      where = (loc.surface === 'cavity' ? 'inside ' : 'on ') + wallName + ', low down, about ' + loc.along.toFixed(1) + ' m along it (marked on the drawing)';
    }
    const subject = names.length === 1 ? 'Reading ' + names[0] + ' is' : 'Readings ' + names.slice().sort((a, b) => (+a || 0) - (+b || 0)).join(', ') + ' are';
    const nearSource = !!sources && nearMarkedSource(seed, sources);
    const msg = !inp.sources.length
      ? 'No water source is marked, but ' + subject.toLowerCase() + ' wet. A source is likely ' + where + '.'
      : nearSource
        ? subject + ' wetter than the model expects this close to the marked source. The leak probably wet the lining directly, or it is bigger than usual. The readings are used as measured.'
        : subject + ' wetter than the marked source' + (inp.sources.length === 1 ? '' : 's') + ' can explain. A second source is likely ' + where + '. Check plumbing, seals and anything above this spot.';
    hints.push({ readingIds: ids, surface: loc.surface, roomId: ri >= 0 ? inp.rooms[ri].id : null, wallId, side: loc.side, pos: loc.pos, along, height, improvement, nearSource, message: msg });
  }
  return hints;
}

// ---------- report (MoistureShapes.report) ----------
function split() { return { measured: 0, estimated: 0, scoper: 0 }; }
const splitAdd = (s, p, x) => { s[p] += x; };
const splitSum = (a, b) => ({ measured: a.measured + b.measured, estimated: a.estimated + b.estimated, scoper: a.scoper + b.scoper });
const splitRound = s => { const o = { measured: r2(s.measured), estimated: r2(s.estimated), scoper: r2(s.scoper) }; o.total = r2(o.measured + o.estimated + o.scoper); return o; };
function cutHeightMm(tide) { const need = (tide + 0.3) * 1000; for (const c of [600, 900, 1200]) if (c >= need - 1e-6) return c; return 1200; }
function typicalTop(tops) { if (!tops.length) return 0; const s = tops.slice().sort((a, b) => a - b); return s[Math.min(s.length - 1, Math.round((s.length - 1) * 0.8))]; }
function runsOf(flags) {
  const out = []; let start = -1;
  flags.forEach((f, i) => { if (f && start < 0) start = i; if (!f && start >= 0) { out.push([start, i - 1]); start = -1; } });
  if (start >= 0) out.push([start, flags.length - 1]);
  return out;
}
function contours(v, nx, ny, iso) {
  if (!nx || !ny) return [];
  const W = nx + 2, H = ny + 2;
  const val = (i, j) => { const x = i - 1, y = j - 1; return x >= 0 && y >= 0 && x < nx && y < ny ? v[y * nx + x] : 0; };
  const centre = (i, j) => [i - 0.5, j - 0.5];
  const point = key => {
    const k = Math.floor(key / 2), i = k % W, j = Math.floor(k / W);
    const [i2, j2] = key % 2 === 0 ? [i + 1, j] : [i, j + 1];
    const a = val(i, j), b = val(i2, j2);
    const t = Math.abs(b - a) > 1e-12 ? clamp((iso - a) / (b - a), 0, 1) : 0.5;
    const c0 = centre(i, j), c1 = centre(i2, j2);
    return add(c0, mul(sub(c1, c0), t));
  };
  const segs = [];
  for (let j = 0; j < H - 1; j++) for (let i = 0; i < W - 1; i++) {
    const a = val(i, j) >= iso, b = val(i + 1, j) >= iso, c = val(i + 1, j + 1) >= iso, d = val(i, j + 1) >= iso;
    const top = 2 * (j * W + i), bottom = 2 * ((j + 1) * W + i), left = 2 * (j * W + i) + 1, right = 2 * (j * W + i + 1) + 1;
    const k = (a ? 1 : 0) | (b ? 2 : 0) | (c ? 4 : 0) | (d ? 8 : 0);
    if (k === 0 || k === 15) continue;
    if (k === 5 || k === 10) {
      const mid = (val(i, j) + val(i + 1, j) + val(i + 1, j + 1) + val(i, j + 1)) / 4 >= iso;
      if ((k === 5) === mid) segs.push([top, right], [bottom, left]); else segs.push([top, left], [right, bottom]);
      continue;
    }
    const e = [];
    if (a !== b) e.push(top);
    if (b !== c) e.push(right);
    if (c !== d) e.push(bottom);
    if (d !== a) e.push(left);
    if (e.length === 2) segs.push([e[0], e[1]]);
  }
  const byKey = new Map();
  segs.forEach((s, i) => { for (const key of s) { if (!byKey.has(key)) byKey.set(key, []); byKey.get(key).push(i); } });
  const used = new Uint8Array(segs.length);
  const loops = [];
  for (let s0 = 0; s0 < segs.length; s0++) {
    if (used[s0]) continue;
    used[s0] = 1;
    const keys = [segs[s0][0]];
    let cur = segs[s0][1], guard = 0;
    while (cur !== keys[0] && guard < segs.length + 2) {
      guard++;
      keys.push(cur);
      const next = (byKey.get(cur) || []).find(x => !used[x]);
      if (next === undefined) break;
      used[next] = 1;
      cur = segs[next][0] === cur ? segs[next][1] : segs[next][0];
    }
    if (keys.length >= 3) loops.push(keys.map(point));
  }
  return loops;
}
function smooth(loop) {
  if (loop.length < 3) return loop;
  const out = [];
  for (let i = 0; i < loop.length; i++) { const a = loop[i], b = loop[(i + 1) % loop.length]; out.push(add(mul(a, 0.75), mul(b, 0.25)), add(mul(a, 0.25), mul(b, 0.75))); }
  return out;
}
function tidy(loop, tol = 0.03) {
  const out = [];
  for (const p of loop) if (!out.length || len(sub(p, out[out.length - 1])) >= tol) out.push([r3(p[0]), r3(p[1])]);
  return out;
}

function evidenceOf(res, match) {
  const locs = [], explained = [];
  for (const c of res.constraints) {
    if (c.isScoper || !match(c.loc)) continue;
    locs.push(c.loc);
    if ('reading' in c.origin) {
      const ch = res.fit.checks.find(x => x.readingId === res.input.readings[c.origin.reading].id);
      if (ch) explained.push(ch.explained);
    }
  }
  return { locs, explained };
}
function confidence(res, cells, locs, explained, reachFactor = 1) {
  if (!cells.length) return { score: 1, level: 'high', readings: locs.length, nearestReading: null, agreement: null };
  const g = res.grid;
  let cover = 0, dsum = 0, dn = 0;
  for (const i of cells) {
    if (res.provenance[i] === 'scoper') { cover += 1; continue; }
    let d = Infinity;
    for (const l of locs) {
      const x = locDistance(l, g.cells[i]);
      if (x !== null) d = Math.min(d, x);
      else if (g.cells[i].surface === 'cavity' && l.wall === g.cells[i].wall && l.surface === 'face') {
        const da = l.along - g.cells[i].along, dz = l.height - g.cells[i].z;
        d = Math.min(d, Math.sqrt(da * da + dz * dz) + 0.3);
      }
    }
    if (isFinite(d)) { cover += Math.exp(-d / 1.0) * reachFactor; dsum += d; dn++; }
  }
  const coverage = cover / cells.length;
  const agreement = explained.length ? explained.filter(Boolean).length / explained.length : null;
  let score = 0.6 * coverage + 0.4 * (agreement === null ? 0.5 : agreement);
  if (!locs.length && !cells.some(i => res.provenance[i] === 'scoper')) score = Math.min(score, 0.3);
  score = r2(clamp(score, 0, 1));
  return { score, level: score >= 0.66 ? 'high' : score >= 0.4 ? 'medium' : 'low', readings: locs.length,
    nearestReading: dn > 0 ? r2(dsum / dn) : null, agreement: agreement === null ? null : r2(agreement) };
}

function report(res) {
  const g = res.grid, inp = res.input, w = res.wetness, prov = res.provenance;
  const wd = DAMP;
  const faces = [], cavities = [], suggestions = [];
  let lining = split(), skirting = split(), cavityLength = 0;
  const roomId = i => i >= 0 && i < inp.rooms.length ? inp.rooms[i].id : null;
  for (const L of g.walls) {
    const wall = inp.walls[L.wall], setup = g.setups[L.wall];
    ['a', 'b'].forEach((side, k) => {
      const firstSuggestion = suggestions.length;
      const wetCells = [];
      const area = split(), soaked = split(), skirt = split();
      const tops = new Array(L.cols).fill(null);
      let any = false, maxH = 0, reachesTop = false;
      for (let c = 0; c < L.cols; c++) {
        let top = null;
        for (let r = 0; r < L.rows; r++) {
          const i = L.cell(side, c, r);
          if (i < 0) continue;
          any = true;
          const x = w[i];
          if (x < wd) continue;
          wetCells.push(i);
          splitAdd(area, prov[i], g.cells[i].area);
          if (x >= WET) splitAdd(soaked, prov[i], g.cells[i].area);
          if (r === 0) splitAdd(skirt, prov[i], L.colWidth);
          const up = L.cell(side, c, r + 1);
          let z;
          if (up >= 0) { const y = w[up]; z = g.cells[i].z + (y < wd && x - y > 1e-9 ? g.h * (x - wd) / (x - y) : g.h * 0.5); }
          else { z = (r + 1) * g.h; if (r === L.rows - 1) reachesTop = true; }
          z = Math.min(z, L.rows * g.h);
          top = Math.max(top === null ? 0 : top, z);
        }
        tops[c] = top;
        if (top !== null) maxH = Math.max(maxH, top);
      }
      if (!any) return;
      const segments = [];
      for (const [a, b] of runsOf(tops.map(t => t !== null))) {
        const seg = [[r3(a * L.colWidth), r3(tops[a])]];
        for (let c = a; c <= b; c++) seg.push([r3((c + 0.5) * L.colWidth), r3(tops[c])]);
        seg.push([r3((b + 1) * L.colWidth), r3(tops[b])]);
        segments.push(seg);
        const runTops = []; for (let c = a; c <= b; c++) runTops.push(tops[c]);
        const tide = typicalTop(runTops);
        const peak = Math.max(...runTops);
        const peakAt = (a + runTops.indexOf(peak) + 0.5) * L.colWidth;
        const from = Math.max(0, a * L.colWidth - 0.3), to = Math.min(wall.length, (b + 1) * L.colWidth + 0.3);
        if (setup.lining(side).name === 'tiled') {
          suggestions.push({ kind: 'inspectCavity', wallId: wall.id, side, roomId: roomId(L.faceRoom[k][a]), from: r2(from), to: r2(to), length: r2(to - from),
            note: 'Tiled face: confirm behind the tiles (inspection hole or the other side) before removing tiles.' });
        } else {
          const cut = cutHeightMm(tide);
          let note = tide + 0.3 > 1.2 + 1e-9 ? 'Moisture reaches the top of the modelled band: measure higher before setting the cut.'
            : 'Tide line ' + Math.round(tide * 1000) + ' mm + 300 mm, rounded up.';
          if (peak > cut / 1000 - 0.15) note += ' Damp locally up to ' + Math.round(peak * 1000) + ' mm about ' + peakAt.toFixed(1) + ' m along: check there before cutting.';
          suggestions.push({ kind: 'stripLining', wallId: wall.id, side, roomId: roomId(L.faceRoom[k][a]), from: r2(from), to: r2(to), cutHeightMm: cut,
            area: r2((to - from) * cut / 1000), length: r2(to - from), note });
        }
      }
      const base = [];
      for (let c = 0; c < L.cols; c++) { const i = L.cell(side, c, 0); base.push(i >= 0 && w[i] >= wd); }
      for (const [a, b] of runsOf(base)) {
        const from = a * L.colWidth, to = (b + 1) * L.colWidth;
        suggestions.push({ kind: 'removeSkirting', wallId: wall.id, side, roomId: roomId(L.faceRoom[k][a]), from: r2(from), to: r2(to), length: r2(to - from) });
      }
      const ev = evidenceOf(res, l => l.surface === 'face' && l.wall === L.wall && l.side === side);
      const roomIdx = L.faceRoom[k].find(x => x >= 0);
      const conf = confidence(res, wetCells, ev.locs, ev.explained);
      for (let s = firstSuggestion; s < suggestions.length; s++) suggestions[s].confidence = conf;
      faces.push({ wallId: wall.id, side, roomId: roomId(roomIdx === undefined ? -1 : roomIdx), lining: setup.lining(side).name, length: r3(wall.length),
        wetArea: splitRound(area), soakedArea: splitRound(soaked), skirting: splitRound(skirt), tideLine: segments, maxHeight: r3(maxH),
        reachesModelTop: reachesTop, confidence: conf });
      lining = splitSum(lining, area);
      skirting = splitSum(skirting, skirt);
    });
    const colWet = [], cavCells = [];
    let maxH = 0;
    for (let c = 0; c < L.cols; c++) {
      let wet = false;
      for (let r = 0; r < L.rows; r++) {
        const i = L.cell('cavity', c, r);
        if (i < 0 || w[i] < wd) continue;
        wet = true; cavCells.push(i); maxH = Math.max(maxH, (r + 1) * g.h);
      }
      colWet.push(wet);
    }
    const runs = runsOf(colWet);
    if (runs.length) {
      const rs = runs.map(([a, b]) => [r2(a * L.colWidth), r2((b + 1) * L.colWidth)]);
      const lenSum = rs.reduce((s, r) => s + (r[1] - r[0]), 0);
      cavityLength += lenSum;
      const ev = evidenceOf(res, l => l.wall === L.wall && l.surface !== 'floor');
      const conf = confidence(res, cavCells, ev.locs, ev.explained, 0.6);
      cavities.push({ wallId: wall.id, runs: rs, wetLength: r2(lenSum), maxHeight: r2(maxH), confidence: conf });
      if (!suggestions.some(s => s.wallId === wall.id && s.kind === 'stripLining')) {
        for (const r of rs) suggestions.push({ kind: 'inspectCavity', wallId: wall.id, side: 'cavity', from: r[0], to: r[1], length: r2(r[1] - r[0]),
          note: 'Estimated wet inside the wall: check with an inspection hole or readings on both faces.', confidence: conf });
      }
    }
  }
  const floors = [];
  let floorTotal = split();
  const byCov = {};
  inp.rooms.forEach((room, ri) => {
    const vals = new Float64Array(g.nx * g.ny);
    const wetCells = [];
    const area = split(), soaked = split();
    const cov = {};
    for (let i = 0; i < g.count; i++) {
      const c = g.cells[i];
      if (c.surface !== 'floor' || c.room !== ri) continue;
      vals[c.row * g.nx + c.col] = w[i];
      if (w[i] < wd) continue;
      wetCells.push(i);
      splitAdd(area, prov[i], c.area);
      if (w[i] >= WET) splitAdd(soaked, prov[i], c.area);
      const k = c.covering || 'other';
      cov[k] = cov[k] || split();
      splitAdd(cov[k], prov[i], c.area);
    }
    if (!wetCells.length) return;
    const loops = contours(vals, g.nx, g.ny, wd).map(loop => tidy(smooth(loop.map(p => add(g.origin, mul(p, g.h)))))).filter(l => l.length >= 3);
    const covs = COVERINGS.filter(c => cov[c]).map(c => ({ covering: c, area: splitRound(cov[c]) }));
    for (const c of COVERINGS) if (cov[c]) byCov[c] = splitSum(byCov[c] || split(), cov[c]);
    floorTotal = splitSum(floorTotal, area);
    const ev = evidenceOf(res, l => l.surface === 'floor' && l.room === ri);
    const conf = confidence(res, wetCells, ev.locs, ev.explained);
    floors.push({ roomId: room.id, name: room.name, polygons: loops, wetArea: splitRound(area), soakedArea: splitRound(soaked), byCovering: covs, confidence: conf });
    for (const ca of covs) if (ca.covering === 'carpet') suggestions.push({ kind: 'liftFlooring', roomId: room.id, covering: 'carpet', polygons: loops,
      area: ca.area.total, note: 'Lift carpet and underlay over the wet area to dry the floor beneath.', confidence: conf });
  });
  const totals = { wallLining: splitRound(lining), floor: splitRound(floorTotal),
    floorByCovering: COVERINGS.filter(c => byCov[c]).map(c => ({ covering: c, area: splitRound(byCov[c]) })),
    skirting: splitRound(skirting), cavityLength: r2(cavityLength) };
  return { faces, cavities, floors, totals, suggestions };
}

// ---------- helpers for drawing ----------
/** The floor as a raster: wetness and provenance per grid square (-1 = not floor). */
/** How far the water travelled to reach each cell (metres, walking the model's own links from the source cells:
 *  down the cavity, under the skirting, across the floor, through doorways). Infinity where it cannot reach.
 *  Used to draw the spread falling away from the source. Cached on the result. */
function travelDistance(res) {
  if (res._travel) return res._travel;
  const g = res.grid, n = g.count, D = new Float64Array(n).fill(Infinity);
  const P3 = i => { const c = g.cells[i]; return [c.pos[0], c.pos[1], c.surface === 'floor' ? 0 : c.z]; };
  const heap = new Heap();
  for (const s of res.sources || []) {
    const i = s.loc ? locCell(s.loc, g) : null;
    if (i !== null && i !== undefined) { D[i] = 0; heap.push(0, i); }
  }
  for (let it = heap.pop(); it; it = heap.pop()) {
    const [d, i] = it;
    if (d > D[i] + 1e-12) continue;
    const pi = P3(i);
    for (let q = g.inStart[i]; q < g.inStart[i + 1]; q++) {
      const j = g.inFrom[q], pj = P3(j);
      const nd = d + Math.hypot(pi[0] - pj[0], pi[1] - pj[1], pi[2] - pj[2]);
      if (nd < D[j] - 1e-12) { D[j] = nd; heap.push(nd, j); }
    }
  }
  return (res._travel = D);
}
function floorField(res) {
  const g = res.grid;
  const n = g.nx * g.ny;
  const wet = new Float64Array(n).fill(-1);
  const prov = new Array(n).fill(null);
  const room = new Int32Array(n).fill(-1), travel = new Float64Array(n).fill(Infinity), T = travelDistance(res);
  for (let i = 0; i < g.count; i++) {
    const c = g.cells[i];
    if (c.surface !== 'floor') continue;
    const k = c.row * g.nx + c.col;
    wet[k] = res.wetness[i]; prov[k] = res.provenance[i]; room[k] = c.room; travel[k] = T[i];
  }
  return { origin: g.origin, h: g.h, nx: g.nx, ny: g.ny, wet, prov, room, travel };
}
/** "Measure here next": the one spot where a reading would teach the map the most. Among the cells the map
 *  only estimates (no reading near, not set by the scoper) and that it thinks are at least half-way to damp, the
 *  one furthest from any reading, favouring the damp edge (where a reading decides how far the water went).
 *  Floors and the bottom 0.6 m of wall faces only, where a meter is used. Null when every likely-wet area already
 *  has a reading within 0.8 m. */
function nextReading(res) {
  const g = res.grid, w = res.wetness, prov = res.provenance, inp = res.input;
  // Points are taken on the side of the wall they are on, and a different room counts as further away: the other
  // side of a wall is a different place to measure, even though it is only a wall's thickness away.
  const sidePt = (pos, z, wall, side) => {
    if (wall >= 0 && (side === 'a' || side === 'b')) { const q = add(pos, mul(inp.walls[wall].normal, sideSign(side) * 0.3)); return [q[0], q[1], z]; }
    return [pos[0], pos[1], z];
  };
  const roomOf = (pos, wall, side) => wall >= 0 && (side === 'a' || side === 'b') ? roomIndexOf(inp, add(pos, mul(inp.walls[wall].normal, sideSign(side) * 0.15))) : roomIndexOf(inp, pos);
  const known = [], measuredFaces = new Set();
  for (const c of res.constraints) {
    if (c.isScoper) continue;
    const l = c.loc, wall = l.surface === 'floor' ? -1 : l.wall, side = l.surface === 'face' ? l.side : null;
    known.push({ p: sidePt(l.pos, l.surface === 'floor' ? 0 : l.height, wall, side), room: l.surface === 'cavity' ? -2 : roomOf(l.pos, wall, side) });
    if (l.surface === 'face') measuredFaces.add(l.wall + ':' + l.side);
  }
  const srcWalls = new Set((res.sources || []).filter(s => s.loc && s.loc.surface !== 'floor').map(s => s.loc.wall));
  const at = i => { const c = g.cells[i]; return sidePt(c.pos, c.surface === 'floor' ? 0 : c.z, c.surface === 'face' ? c.wall : -1, c.surface === 'face' ? c.side : null); };
  const kp = known;
  // floor cells by grid position, to keep the suggestion off the skirting (at least 0.25 m into the room)
  const fl = new Map();
  for (let i = 0; i < g.count; i++) { const c = g.cells[i]; if (c.surface === 'floor') fl.set(c.row * g.nx + c.col, c.room); }
  const m = Math.max(1, Math.round(0.25 / g.h));
  const clear = c => [[m, 0], [-m, 0], [0, m], [0, -m], [m, m], [-m, -m], [m, -m], [-m, m]].every(([dx, dy]) => fl.get((c.row + dy) * g.nx + c.col + dx) === c.room && c.col + dx >= 0 && c.col + dx < g.nx);
  let best = null;
  for (let i = 0; i < g.count; i++) {
    const c = g.cells[i];
    if (prov[i] !== 'estimated' || w[i] < DAMP * 0.5) continue;
    if (c.surface === 'cavity' || (c.surface === 'face' && c.z > 0.6)) continue;
    if (c.surface === 'floor' && !clear(c)) continue;
    const p = at(i), room = c.surface === 'floor' ? c.room : roomOf(c.pos, c.wall, c.side);
    let d = 3;
    for (const k of kp) { const q = k.p; d = Math.min(d, Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) + (k.room !== room && k.room >= 0 && room >= 0 ? 1 : 0)); }
    if (d < 0.8) continue;
    const edge = w[i] < WET ? 1 : 0.75;
    // the unmeasured side of the wall the leak is in: the model sends water both ways, only a reading says how much
    const otherSide = c.surface === 'face' && srcWalls.has(c.wall) && !measuredFaces.has(c.wall + ':' + c.side) && c.z <= 0.35;
    const score = d * edge - (c.surface === 'face' ? 0.05 : 0) + (otherSide ? 1.5 : 0);   // a tie goes to the floor (quicker to meter)
    if (!best || score > best.score + 1e-9) best = { i, d, score, otherSide };
  }
  if (!best) return null;
  const c = g.cells[best.i];
  const wall = c.wall >= 0 ? inp.walls[c.wall] : null;
  const roomIdx = c.surface === 'face' ? roomOf(c.pos, c.wall, c.side) : c.room;
  const room = roomIdx >= 0 && roomIdx < inp.rooms.length ? inp.rooms[roomIdx] : null;
  const far = best.d >= 3 ? 'no reading within 3 m' : 'the nearest reading is ' + best.d.toFixed(1) + ' m away';
  const what = w[best.i] >= WET ? 'it is probably wet' : w[best.i] >= DAMP ? 'it is probably damp' : 'this is about where the damp stops';
  const where = c.surface === 'floor' ? 'Take a floor reading here' : 'Take a wall reading here, about ' + Math.round(c.z * 100) * 10 + ' mm up';
  return { surface: c.surface, pos: [r3(c.pos[0]), r3(c.pos[1])], height: c.surface === 'floor' ? 0 : r3(c.z),
    wallId: wall ? wall.id : null, side: c.surface === 'face' ? c.side : null, along: c.surface === 'face' ? r3(c.along) : null,
    roomId: room ? room.id : null, distance: r2(Math.min(best.d, 3)), wetness: r3(w[best.i]),
    otherSide: !!best.otherSide,
    message: best.otherSide
      ? where + ', on ' + (room && room.name ? 'the ' + room.name + ' side' : 'the other side') + ' of the wall the leak is in: the model sends the water both ways, but there is no reading on this side yet, so how much came through here is a guess.'
      : where + ': the map thinks ' + what + ', but ' + far + ', so this part is a guess.' };
}
/** The model's story of where the water went, in a few plain lines, rebuilt from the result each time a reading
 *  is added or changed: where the leak is and which way it went, then each room it reached (how much floor, how far
 *  from the leak, how high up the walls, and what the readings there say), then where to measure next. It says
 *  the same as the map, in words; it never claims more than the readings show. */
function story(res) {
  const inp = res.input, g = res.grid, w = res.wetness, D = travelDistance(res), lines = [];
  const name = k => k >= 0 && inp.rooms[k] && inp.rooms[k].name ? inp.rooms[k].name : 'the room next door';
  const sideRoom = (wall, side, along) => roomIndexOf(inp, add(inp.walls[wall].point(along), mul(inp.walls[wall].normal, sideSign(side) * 0.15)));
  for (const s of res.sources || []) {
    if (!s.loc) continue;
    const l = s.loc, label = s.source.label || 'Leak';
    if (l.surface === 'floor') { lines.push(`${label}: on the floor of ${name(l.room)}. The model spreads it across the floor and stops it at walls and raised thresholds.`); continue; }
    const ra = sideRoom(l.wall, 'a', l.along), rb = sideRoom(l.wall, 'b', l.along), mm = Math.round(l.height * 100) * 10;
    const between = ra >= 0 && rb >= 0 && ra !== rb ? `the wall between ${name(ra)} and ${name(rb)}` : `a wall of ${name(ra >= 0 ? ra : rb)}`;
    if (l.surface === 'cavity') lines.push(`${label}: inside ${between}, about ${mm} mm up. The model runs it down inside the wall and out under the skirting on both sides; the readings on each side decide how much that side got.`);
    else lines.push(`${label}: on the ${name(l.side === 'a' ? ra : rb)} side of ${between}, about ${mm} mm up, running down that face.`);
  }
  // per room: floor and wall faces
  const rooms = inp.rooms.map(() => ({ cells: 0, reach: 0, wallTop: 0, wet: 0, dry: 0, n: 0 }));
  for (let i = 0; i < g.count; i++) {
    const c = g.cells[i];
    if (w[i] < DAMP) continue;
    if (c.surface === 'floor' && c.room >= 0) { const r = rooms[c.room]; r.cells++; if (isFinite(D[i])) r.reach = Math.max(r.reach, D[i]); }
    else if (c.surface === 'face') { const k = sideRoom(c.wall, c.side, c.along); if (k >= 0) rooms[k].wallTop = Math.max(rooms[k].wallTop, c.z + g.h / 2); }
  }
  for (const c of res.constraints) {
    if (c.isScoper || !c.origin || !('reading' in c.origin)) continue;
    const l = c.loc, k = l.surface === 'floor' ? l.room : l.surface === 'face' ? sideRoom(l.wall, l.side, l.along) : -1;
    if (k < 0) continue;
    rooms[k].n++; if (c.lo >= DAMP) rooms[k].wet++; else if (c.hi < DAMP) rooms[k].dry++;
  }
  rooms.forEach((r, k) => {
    const area = r.cells * g.h * g.h;
    if (area < 0.1 && r.wallTop < 0.1 && !r.dry) return;
    const bits = [];
    if (area >= 0.1) bits.push(`wet floor about ${area.toFixed(1)} m², reaching about ${(Math.round(r.reach * 10) / 10).toFixed(1)} m from the leak`);
    else bits.push('the floor stays dry');
    if (r.wallTop >= 0.1) bits.push(`walls damp up to about ${Math.round(r.wallTop * 10) * 100} mm`);
    const rd = r.n ? `${r.n} reading${r.n === 1 ? '' : 's'} here (${[r.wet ? r.wet + ' damp or wet' : '', r.dry ? r.dry + ' dry' : '', r.n - r.wet - r.dry ? (r.n - r.wet - r.dry) + ' borderline' : ''].filter(Boolean).join(', ')})` : 'no readings here yet, so this is the model\'s guess';
    lines.push(`${name(k)}: ${bits.join('; ')}. ${rd[0].toUpperCase() + rd.slice(1)}.`);
  });
  const nx = nextReading(res);
  if (nx) lines.push('Next: ' + nx.message);
  return lines;
}
/** Every wall face as a field (columns along the wall from end a, rows up from the floor), for drawing on elevations
 *  and in 3D: { wallId, side, cols, rows, colWidth, h, wet, prov }. Index k = row * cols + col; -1 where no cell. */
function faceFields(res) {
  const g = res.grid, out = [], T = travelDistance(res);
  for (const L of g.walls) {
    const wall = res.input.walls[L.wall];
    for (const side of ['a', 'b']) {
      const n = L.cols * L.rows, wet = new Float64Array(n).fill(-1), prov = new Array(n).fill(null), travel = new Float64Array(n).fill(Infinity);
      let any = false;
      for (let c = 0; c < L.cols; c++) for (let r = 0; r < L.rows; r++) {
        const i = L.cell(side, c, r);
        if (i < 0) continue;
        any = true; wet[r * L.cols + c] = res.wetness[i]; prov[r * L.cols + c] = res.provenance[i]; travel[r * L.cols + c] = T[i];
      }
      if (any) out.push({ wallId: wall.id, side, cols: L.cols, rows: L.rows, colWidth: L.colWidth, h: g.h, wet, prov, travel });
    }
  }
  return out;
}
/** Per wall face, per column: the wetness at the base row and its provenance (for a strip along the wall). */
function wallBase(res) {
  const g = res.grid, out = [];
  for (const L of g.walls) {
    const wall = res.input.walls[L.wall];
    for (const side of ['a', 'b']) {
      const cols = [];
      for (let c = 0; c < L.cols; c++) {
        const i = L.cell(side, c, 0);
        if (i < 0) { cols.push(null); continue; }
        let top = 0;
        for (let r = 0; r < L.rows; r++) { const j = L.cell(side, c, r); if (j >= 0 && res.wetness[j] >= DAMP) top = (r + 1) * g.h; }
        cols.push({ along: (c + 0.5) * L.colWidth, w: res.wetness[i], prov: res.provenance[i], top });
      }
      out.push({ wallId: wall.id, side, colWidth: L.colWidth, cols });
    }
  }
  return out;
}

const api = { version: '1.0', DAMP, WET, input, run, report, floorField, faceFields, travelDistance, story, nextReading, wallBase, makeScale, stateOf, parseCovering, inferSourceType,
  contours, smooth, tidy, interpolate, flood, Grid, G, intensityName, PROFILES };
if (typeof module === 'object' && module.exports) module.exports = api;
if (root) root.SecureScanMoisture = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
