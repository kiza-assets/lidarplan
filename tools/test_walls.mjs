// Test de l'analyse des parois de la visionneuse (bloc entre « BEGIN WALLS » et « END WALLS » de viewer/index.html).
// Usage : node tools/test_walls.mjs [scan.json …]   (code de sortie 0 si tout passe)
// Sans argument : scan synthétique (pièce 10 × 8 m, trou 6,00 × 3,30 m à parois à 20°) + échantillon version 1 du dépôt.
// Avec des chemins de scan.json : chaque fichier est analysé et ses résultats sont imprimés ; échec seulement si plantage ou > 5 s.
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const html = fs.readFileSync(path.join(here, '..', 'viewer', 'index.html'), 'utf8');
const a = html.indexOf('// BEGIN WALLS'), b = html.indexOf('// END WALLS');
if (a < 0 || b < 0) { console.error('Bloc BEGIN WALLS / END WALLS introuvable'); process.exit(1); }
const W = vm.runInNewContext(html.slice(a, b) + '\n({ surfaceFromScan, estimateTheta, fouilleZone, defaultLevels, sections, wallSlopes, wallPlanes, roomDims, uncertainty, analyze, toDXF, toSVG, fmtCote, fmtM })', {});

let fails = 0;
const check = (cond, msg) => { console.log((cond ? 'ok   ' : 'ECHEC') + ' ' + msg); if (!cond) fails++; };
const cm = v => (v * 100).toFixed(1).replace('.', ',') + ' cm';

// ---------- Scan synthétique (déterministe) ----------
function rng(seed) { return () => { seed |= 0; seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; };
function synthScan({ doubled = false, noDupes = false } = {}) {
  const R = rng(12345), gauss = () => { let s = 0; for (let i = 0; i < 4; i++) s += R(); return (s - 2) * 1.7; };
  const noise = () => gauss() * 0.003 / 1.0, T = Math.tan(20 * Math.PI / 180), RX = 5, RZ = 4, PX = 3, PZ = 1.65, PD = 1.15, H = 2.5;
  const walls = [], voxels = [], floor = [];
  const mm = v => Math.round(v * 1000);
  const cell = (x, y, z, nx, nz) => walls.push([mm(x), mm(y), mm(z), 20, Math.round(nx * 1000), Math.round(nz * 1000)]);
  const step = 0.02;
  // Murs de la pièce : normales vers l'intérieur. Mur x = +5 : 50 % des cellules décalées de 5 cm dans la variante dédoublée.
  for (let y = 0.01; y < H; y += step) {
    for (let s = -RZ + 0.01; s < RZ; s += step) {
      const dub = doubled && R() < 0.5 ? 0.05 : 0;
      cell(-RX + noise(), y, s, 1, 0); cell(RX + dub + noise(), y, s, -1, 0);
    }
    for (let s = -RX + 0.01; s < RX; s += step) { cell(s, y, -RZ + noise(), 0, 1); cell(s, y, RZ + noise(), 0, -1); }
  }
  // Parois du trou à 20° (rugosité ±3 cm, normale horizontale vers l'intérieur du trou, jitter de 5°).
  const jit = () => (R() - .5) * 2 * 5 * Math.PI / 180;
  for (let l = 0.01; l < PD / Math.cos(20 * Math.PI / 180); l += step) {
    const d = l * Math.cos(20 * Math.PI / 180), inset = d * T;
    for (let s = -PZ + inset; s < PZ - inset; s += step) {
      const r1 = (R() - .5) * 0.06, r2 = (R() - .5) * 0.06, j1 = jit(), j2 = jit();
      cell(-PX + inset - r1, -d, s, Math.cos(j1), Math.sin(j1)); cell(PX - inset + r2, -d, s, -Math.cos(j2), Math.sin(j2));
    }
    for (let s = -PX + inset; s < PX - inset; s += step) {
      const r1 = (R() - .5) * 0.06, r2 = (R() - .5) * 0.06, j1 = jit(), j2 = jit();
      cell(s, -d, -PZ + inset - r2, Math.sin(j1), Math.cos(j1)); cell(s, -d, PZ - inset + r2, Math.sin(j2), -Math.cos(j2));
    }
  }
  // Sol : colonnes de 5 cm. Bord du trou en biseau, fond à −1,15.
  const depthAt = (x, z) => { const d = Math.min(PX - Math.abs(x), PZ - Math.abs(z)) / T; return d <= 0 ? 0 : Math.min(PD, d); };
  const wallZone = (x, z) => Math.abs(x) > RX - 0.05 || Math.abs(z) > RZ - 0.05;
  for (let i = -RX * 20; i < RX * 20; i++) for (let k = -RZ * 20; k < RZ * 20; k++) {
    const x = (i + .5) * 0.05, z = (k + .5) * 0.05, fy = -depthAt(x, z) + noise();
    floor.push([i, k, mm(x), mm(z), mm(fy), 9, 0, mm(fy), 0, mm(x), mm(z)]);
    if (!wallZone(x, z)) voxels.push([i, 0, k, 9, mm(x), mm(fy), mm(z)]);
  }
  // Quelques voxels posés sur les murs de la pièce (à 1 cm d'une cellule) : ils doivent être écartés par le dédoublonnage.
  const dupes = noDupes ? 0 : 50;
  for (let q = 0; q < dupes; q++) { const c = walls[q * 7]; voxels.push([0, 0, 0, 5, c[0] + 10, c[1], c[2]]); }
  return { obj: { format: 'lidarplan-scan', version: 2, meta: { name: 'synthetique', referenceY: 0, closureDY: 0.004, closureDH: 0.006 }, voxel_fields: ['i', 'layer', 'k', 'count', 'x', 'y', 'z'], voxels, floor_fields: ['i', 'k', 'x', 'z', 'floor_y', 'count', 'wall', 'top_y', 'structure', 'wall_x', 'wall_z'], floor, wall_fields: ['x', 'y', 'z', 'count', 'nx', 'nz'], walls }, nWalls: walls.length, nVox: voxels.length - dupes, dupes: 50 };
}

function planOf(res, nx, nz) { return res.planes.filter(p => Math.abs(p.nx * nx + p.nz * nz) > 0.99); }

console.log('--- Scan synthétique ---');
{
  const t0 = performance.now(), { obj, nWalls, nVox, dupes } = synthScan();
  const surf = W.surfaceFromScan(obj);
  const bare = synthScan({ noDupes: true }).obj, surf0 = W.surfaceFromScan(bare);
  check(surf.n === surf0.n && surf.n < nWalls + nVox + dupes && surf.n > nWalls, 'dédoublonnage voxels/murs : ' + surf.n + ' points, dont ' + surf.src.reduce((a, v) => a + v, 0) + ' cellules de mur ; les ' + dupes + ' voxels posés sur un mur sont écartés (même résultat sans eux : ' + surf0.n + ')');
  const theta = W.estimateTheta(surf);
  check(Math.abs(Math.sin(2 * theta)) < 0.02, 'orientation des murs : θ = ' + (theta * 180 / Math.PI).toFixed(2) + '°');
  const tan = Math.tan(20 * Math.PI / 180), levels = [-0.10, -0.60, -1.05];
  const secs = W.sections(surf, 0, levels, 0.01, 0);
  secs.forEach(s => {
    const ew = 6 - 2 * -s.h * tan, el = 3.3 - 2 * -s.h * tan;
    check(Math.abs(s.width - ew) <= 0.03 && Math.abs(s.length - el) <= 0.03, 'coupe ' + s.h.toFixed(2) + ' : ' + s.width.toFixed(3) + ' × ' + s.length.toFixed(3) + ' m (attendu ' + ew.toFixed(3) + ' × ' + el.toFixed(3) + ' ±3 cm)');
  });
  const sl = W.wallSlopes(secs[0], secs[2], 0.95);
  for (const k of ['+u', '-u', '+v', '-v']) check(sl[k] && Math.abs(sl[k].deg.med - 20) <= 2, 'pente médiane côté ' + k + ' : ' + (sl[k] ? sl[k].deg.med.toFixed(1) + '° (min ' + sl[k].deg.min.toFixed(1) + ', max ' + sl[k].deg.max.toFixed(1) + '), recul ' + sl[k].recul.med.toFixed(1) + ' cm' : 'absente') + ' (attendu 20° ±2°)');
  const wp = W.wallPlanes(surf, 0), dims = W.roomDims(wp.planes).filter(d => d.y > 0.3).map(d => d.dist);
  check(dims.some(d => Math.abs(d - 10) <= 0.01) && dims.some(d => Math.abs(d - 8) <= 0.01), 'pièce : cotes ' + dims.map(d => d.toFixed(3)).join(' et ') + ' m (attendu 10,00 × 8,00 ±1 cm)');
  check(wp.dedoublements.length === 0, 'aucun dédoublement signalé (' + wp.dedoublements.length + ')');
  const pitPl = wp.planes.filter(p => p.y1 < 0.05);
  check(pitPl.length === 4 && pitPl.every(p => Math.abs(p.talus - 20) <= 2), 'plans de la fouille : ' + pitPl.length + ', talus ' + pitPl.map(p => p.talus.toFixed(1) + '°').join(', ') + ' (attendu 4 plans à 20° ±2°)');
  const an = W.analyze(obj, { surf, theta });
  check(an.sections.length >= 10 && an.unc === 0.01, 'analyze : ' + an.sections.length + ' coupes, incertitude ' + an.unc + ' m (max(0,01 ; 0,004 ; 0,006))');
  const model = { name: 'synthetique', date: '2026-12-11', theta, zero: [0, 0], unc: an.unc, sections: an.sections, planes: an.planes, dims: an.dims };
  const dxf = W.toDXF(model), svg = W.toSVG(model, 50);
  check(/COURBES/.test(dxf) && /POLYLINE/.test(dxf) && /MURS/.test(dxf) && /COTES/.test(dxf) && /ZERO/.test(dxf) && dxf.trim().endsWith('EOF') && !/[^\x00-\x7e]/.test(dxf), 'DXF : ' + dxf.split('\n').length + ' lignes, 4 calques, ASCII');
  check(svg.startsWith('<?xml') && svg.includes('cotes ±1 cm') === false && /±\d+ cm/.test(svg) && svg.trim().endsWith('</svg>'), 'SVG : ' + svg.length + ' caractères, cartouche avec précision');
  check(/\(non contrôlé\)/.test(W.fmtCote(5.8231, null)) && W.fmtCote(5.8231, 0.012) === '5,82 m ± 1 cm', 'format des cotes : ' + W.fmtCote(5.8231, 0.012) + ' / ' + W.fmtCote(5.8231, null));
  console.log('temps synthétique : ' + Math.round(performance.now() - t0) + ' ms');
}
console.log('--- Variante : mur doublé à 5 cm ---');
{
  const { obj } = synthScan({ doubled: true }), surf = W.surfaceFromScan(obj), wp = W.wallPlanes(surf, 0);
  check(wp.dedoublements.length >= 1 && wp.dedoublements.every(d => d.ecart_cm >= 4 && d.ecart_cm <= 6), 'dédoublement signalé : ' + wp.dedoublements.map(d => d.ecart_cm + ' cm — ' + d.message).join(' ; '));
}

// ---------- Fichiers réels ----------
const sample = path.join(here, '..', 'samples', 'fouille-simulee-10cm', 'scan.json');
const files = [...process.argv.slice(2)];
if (fs.existsSync(sample)) files.push(sample);
for (const f of files) {
  console.log('--- ' + (f === sample ? 'samples/fouille-simulee-10cm/scan.json (version 1)' : path.basename(path.dirname(f))) + ' ---');
  try {
    const obj = JSON.parse(fs.readFileSync(f, 'utf8'));
    const t0 = performance.now(), an = W.analyze(obj), dt = performance.now() - t0, ms = Math.round(dt);
    console.log('version ' + obj.version + ' · ' + an.surf.n + ' points (' + an.surf.nWall + ' cellules de mur) · analyse en ' + ms + ' ms · θ ' + (an.theta * 180 / Math.PI).toFixed(1) + '° · 0 à y = ' + an.ref.toFixed(3) + ' · incertitude ' + (an.unc == null ? 'non contrôlée' : cm(an.unc)));
    const dims = an.dims.filter(d => d.y > 0.3).map(d => W.fmtCote(d.dist, an.unc));
    console.log('pièce (cotes à mi-hauteur au-dessus du 0) : ' + (dims.join(' · ') || (an.notes || 'aucune')));
    const pit = an.dims.filter(d => d.y < 0).map(d => W.fmtCote(d.dist, an.unc) + (d.top != null ? ' (haut ' + d.top.toFixed(2) + ', bas ' + d.bottom.toFixed(2) + ')' : ''));
    console.log('trou, plans moyens face à face : ' + (pit.join(' · ') || 'aucun'));
    console.log('fond à ' + (an.fond == null ? '–' : an.fond.toFixed(3)) + ' m · ' + an.sections.length + ' coupes');
    const pick = [-0.10, -0.60, -1.05];
    const near = h => an.sections.reduce((p, s) => (!p || Math.abs(s.h - h) < Math.abs(p.h - h)) ? s : p, null);
    if (an.sections.length) {
      const cuts = an.levels.length ? pick.map(h => W.sections(an.surf, an.ref, [h], 0.01, an.theta, an.zone)[0]) : [];
      cuts.forEach(s => console.log('coupe ' + s.h.toFixed(2) + ' : ' + (s.width == null || s.length == null ? 'cote non mesurable (paroi peu couverte), ' + s.count + ' points' : s.width.toFixed(2) + ' × ' + s.length.toFixed(2) + ' m (' + s.count + ' points)')));
      const sl = W.wallSlopes(cuts[0], cuts[2], 0.95);
      for (const k of ['+u', '-u', '+v', '-v']) console.log('pente côté ' + k + ' : ' + (sl[k] ? sl[k].deg.med.toFixed(1) + '° (min ' + sl[k].deg.min.toFixed(1) + ', max ' + sl[k].deg.max.toFixed(1) + '), recul ' + sl[k].recul.med.toFixed(1) + ' cm' : 'absente'));
    } else console.log('pas de fouille détectée');
    console.log('plans moyens : ' + an.planes.length + (an.planes.length ? ' · talus ' + an.planes.filter(p => p.y1 < 0.05).map(p => p.talus.toFixed(1) + '° (bosses ' + p.bosses[0].toFixed(1) + ' à ' + p.bosses[1].toFixed(1) + ' cm)').join(', ') : ''));
    console.log('dédoublements : ' + (an.dedoublements.length ? an.dedoublements.map(d => d.message).join(' ; ') : 'aucun'));
    const nm = path.basename(path.dirname(f));
    if (nm === 'piece-80m2-5cm') {
      const six = an.dims.find(d => d.y < 0 && Math.abs(d.dist - 6) <= 0.02);
      check(an.planes.length === 8 && !!six, 'piece-80m2-5cm : ' + an.planes.length + ' plans (8 attendus), cote du trou 6,00 m ±2 cm : ' + (six ? W.fmtM(six.dist) : 'absente'));
    }
    if (nm === 'piece-80m2-5cm-derive3cm') {
      check(an.planes.length === 8, 'derive3cm : ' + an.planes.length + ' plans (8 attendus)');
      const c = W.sections(an.surf, an.ref, [-1.05], 0.01, an.theta, an.zone)[0];
      check(c.width != null && Math.abs(c.width - 6) <= 0.04 && Math.abs(c.length - 3.3) <= 0.04, 'derive3cm coupe -1,05 : ' + (c.width == null ? 'non mesurable' : c.width.toFixed(2) + ' × ' + c.length.toFixed(2)) + ' m (6,00 × 3,30 ±4 cm)');
    }
    check(dt <= 5000, 'temps ' + ms + ' ms (limite 5000)');
    if (f === sample) check(an.sections.length >= 3, 'échantillon v1 : ' + an.sections.length + ' coupes (≥ 3 attendues), notes : ' + an.notes);
  } catch (e) { console.log(e.stack); check(false, 'plantage sur ' + f + ' : ' + e.message); }
}
console.log(fails ? '\n' + fails + ' échec(s)' : '\nTout passe.');
process.exit(fails ? 1 : 0);
