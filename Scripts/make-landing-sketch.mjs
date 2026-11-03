// Draws the pencil sketch used as the landing page's icon (yubi.html in the sibling
// littlebobert.github.io repository) as a flipbook, in the way of Karui's, Umete's, Sasu's,
// Kehai's and Shadan's: the raised hand of the statue in Yubi's icon, close, rises open
// into the sky, folds to point one finger, and taps the sky once, which ripples out in
// red; then it sinks away. Each drawing is redrawn with fresh wobble, so it boils like
// pencil on paper. Writes assets/yubi-icon-sketch.mp4, and the hand pointing with its tap
// ringed as assets/yubi-icon-sketch.jpg. Nothing is committed or pushed.
//
//     node Scripts/make-landing-sketch.mjs
//
// Needs ffmpeg, and Playwright from Karui's AppStoreScreenshots/node_modules, or the
// package.json of another install in PLAYWRIGHT_FROM.
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const site = process.env.LANDING_SITE ?? join(root, "../littlebobert.github.io");
const { chromium } = createRequire(process.env.PLAYWRIGHT_FROM ?? join(root, "../karui/AppStoreScreenshots/package.json"))("playwright");

const fps = 12;
// Drawn large for its detail, then brought down to 4 times the page's 56-point icon.
const drawnSize = 560;
const outputSize = 224;
// Fine lines go pale when brought down that far: deepens the pencil and leaves the paper.
const deepen = "curves=all='0/0 0.45/0.2 0.72/0.6 0.86/0.86 1/1'";
const graphite = "#34342f";
const paper = "#f5f1e9";
// Pencil, with one red for the tap.
const skyTone = "#bdbab2";
const red = "#d63a2c";

let seed = 11;
const rand = () => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646;
const j = (a) => (rand() - 0.5) * 2 * a;
const lerp = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
const mix = (a, b, t) => a + (b - a) * t;
const along = (p, v, by) => [p[0] + v[0] * by, p[1] + v[1] * by];
const polar = (p, degrees, by) => along(p, [Math.cos((degrees * Math.PI) / 180), Math.sin((degrees * Math.PI) / 180)], by);
const line = (a, b, n = 8) => Array.from({ length: n + 1 }, (_, i) => lerp(a, b, i / n));
const smooth = (t) => t * t * (3 - 2 * t);
const part = (t, from, to) => smooth(Math.min(1, Math.max(0, (t - from) / (to - from))));
const pathOf = (points) => `M${points.map((p) => `${p[0].toFixed(1)} ${p[1].toFixed(1)}`).join("L")}Z`;

// A smooth curve through the points, closed or open.
function spline(points, closed, steps = 6) {
  const n = points.length, out = [];
  const get = (i) => (closed ? points[(i + n) % n] : points[Math.max(0, Math.min(n - 1, i))]);
  for (let i = 0; i < (closed ? n : n - 1); i++) {
    const p0 = get(i - 1), p1 = get(i), p2 = get(i + 1), p3 = get(i + 2);
    for (let s = 0; s < steps; s++) {
      const t = s / steps, t2 = t * t, t3 = t2 * t;
      out.push([0, 1].map((k) => 0.5 * (2 * p1[k] + (p2[k] - p0[k]) * t + (2 * p0[k] - 5 * p1[k] + 4 * p2[k] - p3[k]) * t2 + (3 * p1[k] - p0[k] - 3 * p2[k] + p3[k]) * t3)));
    }
  }
  out.push(closed ? out[0] : points[n - 1]);
  return out;
}

// One pressed line as a filled shape: thin where the pencil lands and lifts, fuller in the
// middle, with the pressure drifting along the way. As in the others.
function brush(points, width, opacity, { color = graphite, wobble = 2.5, shift = 2, overshoot = 6, heavy = 0.6 } = {}) {
  const ox = j(shift), oy = j(shift), phase = rand() * 6.28, freq = 0.012 + rand() * 0.01, drift = rand() * 6.28;
  const dense = [];
  points.forEach((p, i) => {
    dense.push(p);
    if (i < points.length - 1) dense.push(lerp(p, points[i + 1], 1 / 3), lerp(p, points[i + 1], 2 / 3));
  });
  let travelled = 0;
  const pts = dense.map((p, i) => {
    if (i) travelled += Math.hypot(p[0] - dense[i - 1][0], p[1] - dense[i - 1][1]);
    return [p[0] + ox + Math.sin(travelled * freq + phase) * wobble, p[1] + oy + Math.cos(travelled * freq * 1.3 + phase) * wobble];
  });
  const first = pts[0], next = pts[1], last = pts[pts.length - 1], before = pts[pts.length - 2];
  const reach = (p, q, by) => { const d = Math.hypot(p[0] - q[0], p[1] - q[1]) || 1; return [p[0] + ((p[0] - q[0]) / d) * by, p[1] + ((p[1] - q[1]) / d) * by]; };
  pts.unshift(reach(first, next, rand() * overshoot));
  pts.push(reach(last, before, rand() * overshoot));
  const left = [], right = [];
  pts.forEach((p, i) => {
    const q = pts[Math.min(i + 1, pts.length - 1)], o = pts[Math.max(i - 1, 0)];
    const d = Math.hypot(q[0] - o[0], q[1] - o[1]) || 1, nx = -(q[1] - o[1]) / d, ny = (q[0] - o[0]) / d;
    const t = i / (pts.length - 1);
    const pressure = (1 - heavy + heavy * Math.sin(Math.PI * t) ** 0.55) * (0.82 + 0.18 * Math.sin(t * 9 + drift));
    const half = (width * pressure) / 2;
    left.push([p[0] + nx * half, p[1] + ny * half]);
    right.unshift([p[0] - nx * half, p[1] - ny * half]);
  });
  const outline = [...left, ...right];
  let d = `M${outline[0][0].toFixed(1)} ${outline[0][1].toFixed(1)}`;
  for (let i = 1; i < outline.length; i++) {
    const m = lerp(outline[i], outline[(i + 1) % outline.length], 0.5);
    d += `Q${outline[i][0].toFixed(1)} ${outline[i][1].toFixed(1)} ${m[0].toFixed(1)} ${m[1].toFixed(1)}`;
  }
  return `<path d="${d}Z" fill="${color}" opacity="${(opacity * (0.82 + rand() * 0.3)).toFixed(2)}"/>`;
}

// Diagonal strokes across a box, rising to the right, to tone what they're clipped to.
function hatch(x0, x1, bottom, top, gap, width, tone, opacity, slope = 0.58) {
  let s = "";
  for (let x = x0; x < x1; x += gap + rand() * gap * 0.35) {
    s += brush(line([x, bottom], [x + (bottom - top) * slope, top], 4), width, opacity, { color: tone, wobble: 1.5, shift: 1, overshoot: 0, heavy: 0.3 });
  }
  return s;
}

// The sky, toned with the side of the pencil, deepest at the top as the photo's blue is:
// short, broad, faint strokes, more of them overlapping higher up.
function sky() {
  let s = "";
  for (let y = -20; y < 1060; y += 15 + rand() * 6) {
    const depth = Math.max(0, 1 - y / 1060);
    for (let x = -60 + j(40); x < 1080; x += 70 + rand() * 60) {
      if (rand() > 0.25 + 0.75 * depth) continue;
      const length = 50 + rand() * 70;
      s += brush(line([x, y + length * 0.3], [x + length, y - length * 0.3], 2), 18, 0.12 + 0.16 * depth, { color: skyTone, wobble: 1, shift: 2, overshoot: 0, heavy: 0.8 });
    }
  }
  return s;
}

// A drawn outline: one sure line, and a fainter one searching around it, as a pencil
// drawing from life has.
function contour(points, width = 10, opacity = 1) {
  return brush(points, width, opacity, { wobble: 1.5, shift: 1, heavy: 0.7, overshoot: 5 })
    + brush(points, width * 0.45, opacity * 0.4, { wobble: 3, shift: 4, heavy: 0.4, overshoot: 14 });
}

// Hatching over a region, crossed the other way too where it's `deep`. Each clip is named
// afresh within a drawing.
let clips = 0;
function shading(region, opacity = 0.5, deep = false, gap = 10) {
  const id = `shade${clips++}`;
  const xs = region.map((p) => p[0]), ys = region.map((p) => p[1]);
  const [x0, x1, top, bottom] = [Math.min(...xs) - 10, Math.max(...xs) + 10, Math.min(...ys) - 10, Math.max(...ys) + 10];
  let s = `<clipPath id="${id}"><path d="${pathOf(region)}"/></clipPath><g clip-path="url(#${id})">`;
  s += hatch(x0 - (bottom - top) * 0.58, x1, bottom, top, gap, 6, graphite, opacity);
  if (deep) s += hatch(x0, x1 + (bottom - top) * 0.9, bottom, top, gap * 1.25, 5, graphite, opacity * 0.75, -0.9);
  return `${s}</g>`;
}

const ellipse = (c, rx, ry) => Array.from({ length: 16 }, (_, k) => [c[0] + Math.cos((k / 16) * Math.PI * 2) * rx, c[1] + Math.sin((k / 16) * Math.PI * 2) * ry]);

// A tapering tube along points: its edges, and its outline rounded at both ends. The
// shadow side is the edge further right, away from the light at the upper left.
function tube(points, widths) {
  const center = spline(points, false, 5);
  const widthAt = (i) => {
    const t = (i / (center.length - 1)) * (widths.length - 1), k = Math.min(Math.floor(t), widths.length - 2);
    return mix(widths[k], widths[k + 1], t - k);
  };
  const left = [], right = [];
  center.forEach((p, i) => {
    const q = center[Math.min(i + 1, center.length - 1)], o = center[Math.max(i - 1, 0)];
    const d = Math.hypot(q[0] - o[0], q[1] - o[1]) || 1, nx = -(q[1] - o[1]) / d, ny = (q[0] - o[0]) / d, half = widthAt(i) / 2;
    left.push([p[0] + nx * half, p[1] + ny * half]);
    right.push([p[0] - nx * half, p[1] - ny * half]);
  });
  const cap = (end, toward, half) => {
    const d = Math.hypot(end[0] - toward[0], end[1] - toward[1]) || 1, u = [(end[0] - toward[0]) / d, (end[1] - toward[1]) / d], n = [-u[1], u[0]];
    return Array.from({ length: 7 }, (_, k) => { const a = (k / 6) * Math.PI; return [end[0] + (n[0] * Math.cos(a) + u[0] * Math.sin(a)) * half, end[1] + (n[1] * Math.cos(a) + u[1] * Math.sin(a)) * half]; });
  };
  const last = center.length - 1;
  const endCap = cap(center[last], center[last - 1], widthAt(last) / 2);
  const startCap = cap(center[0], center[1], widthAt(0) / 2);
  const meanX = (edge) => edge.reduce((sum, p) => sum + p[0], 0) / edge.length;
  const dark = meanX(right) > meanX(left) ? right : left;
  return {
    outline: [...left, ...endCap, ...[...right].reverse(), ...startCap],
    edges: [...left, ...endCap, ...[...right].reverse()],
    shadow: [...center, ...[...dark].reverse()],
    center, widthAt,
  };
}

// A tube with paper under it, shaded on its dark side, outlined along its sides and end.
function form(t, { deep = false, weight = 10, opacity = 0.5 } = {}) {
  return `<path d="${pathOf(t.outline)}" fill="${paper}"/>` + shading(t.shadow, opacity, deep) + contour(t.edges, weight);
}

// A light crease across a tube at a fraction of its length.
function crease(t, at, opacity = 0.6) {
  const i = Math.round(at * (t.center.length - 1)), p = t.center[i], q = t.center[Math.min(i + 1, t.center.length - 1)], o = t.center[Math.max(i - 1, 0)];
  const d = Math.hypot(q[0] - o[0], q[1] - o[1]) || 1, n = [-(q[1] - o[1]) / d, (q[0] - o[0]) / d], half = t.widthAt(i) * 0.3;
  return brush([along(p, n, half), along(along(p, n, 0), [(q[0] - o[0]) / d, (q[1] - o[1]) / d], -4), along(p, n, -half)], 5, opacity, { wobble: 0.5, shift: 0.5, overshoot: 0 });
}

// The statue's raised right hand, close, as at the top of the photo, its palm toward us
// and its thumb on our right. Each finger is three joints, bent toward us by `bends`:
// drawn flat on the page, a joint bent past square folds the rest of the finger back
// down in front of the palm, as a curled finger looks from the front.
const joints = [0.46, 0.3, 0.24];
const fingers = [
  { base: [452, 410], angle: -104, curve: -3, length: 98, widths: [34, 31, 28, 24] },
  { base: [492, 392], angle: -95, curve: -2, length: 126, widths: [40, 36, 32, 28] },
  { base: [534, 386], angle: -88, curve: 1, length: 138, widths: [42, 38, 34, 29] },
  { base: [574, 394], angle: -80, curve: 3, length: 130, widths: [41, 37, 33, 28], points: true },
];
const open = [6, 8, 8], curled = [38, 92, 55];

function finger(f, angle, bends, at) {
  let p = at(f.base), phi = 0;
  const points = [p], folds = [];
  joints.forEach((share, k) => {
    phi += bends[k];
    const c = Math.cos((phi * Math.PI) / 180);
    p = polar(p, angle + f.curve * k, f.length * share * c);
    points.push(p);
    folds.push(c < 0);
  });
  const fold = folds.indexOf(true);
  if (fold < 1) return { up: tube(points, f.widths), joints: true, tip: polar(p, angle, f.widths[3] / 2) };
  return { up: tube(points.slice(0, fold + 1), f.widths.slice(0, fold + 1)), down: tube(points.slice(fold), f.widths.slice(fold)), tip: p };
}

const palmShape = [[436, 416], [424, 470], [428, 540], [454, 598], [512, 612], [566, 600], [598, 556], [614, 500], [604, 446], [596, 400], [556, 386], [514, 382], [472, 392]];

// lift is how far below its place the hand is, point how far the other fingers and thumb
// have folded to leave the index finger up, and tap how far it has dipped for the tap.
function hand({ lift, point, tap }) {
  const dy = lift + 26 * tap;
  const at = (p) => [p[0], p[1] + dy];
  const ats = (points) => points.map(at);
  let s = "";

  // The forearm, swelling below the wrist, lit from the left, with the line of its muscle.
  const armLeft = ats([[462, 592], [448, 680], [424, 800], [430, 950], [470, 1130]]);
  const armRight = ats([[566, 596], [592, 680], [634, 780], [660, 920], [690, 1130]]);
  const arm = [...spline(armLeft, false, 5), ...spline(armRight, false, 5).reverse()];
  s += `<clipPath id="arm"><path d="${pathOf(arm)}"/></clipPath><path d="${pathOf(arm)}" fill="${paper}"/><g clip-path="url(#arm)">`;
  s += shading([...spline(ats([[536, 600], [566, 700], [590, 820], [612, 1130]]), false, 4), ...spline(armRight, false, 5).reverse()], 0.5);
  s += shading(ats([[610, 760], [700, 760], [720, 1130], [630, 1130]]), 0.4, true) + "</g>";
  s += contour(spline(armLeft, false, 5), 8, 0.85) + contour(spline(armRight, false, 5), 12);
  s += brush(spline(ats([[476, 690], [502, 800], [520, 920]]), false, 4), 6, 0.45, { overshoot: 4 });

  // The fingers: the parts rising from the palm behind it, the parts folded down in front.
  const drawn = fingers.map((f) => f.points
    ? finger(f, mix(f.angle, -89, point), [4, 5, 5], at)
    : finger(f, f.angle, open.map((b, k) => mix(b, curled[k], point)), at));
  for (const d of drawn) {
    s += form(d.up);
    if (d.joints) s += crease(d.up, 0.47) + crease(d.up, 0.77, 0.45);
  }

  // The palm, its heel and the mound under the thumb rounding its sides, shaded on the right
  // and in its hollow, with its lines.
  const palm = spline(ats(palmShape), true, 5);
  s += `<clipPath id="palm"><path d="${pathOf(palm)}"/></clipPath><path d="${pathOf(palm)}" fill="${paper}"/><g clip-path="url(#palm)">`;
  s += shading(ats([[560, 380], [660, 380], [660, 640], [540, 640], [570, 520]]), 0.5);
  s += shading(ellipse(at([508, 506]), 46, 62), 0.28);
  for (const d of drawn) if (d.down) s += shading(ellipse(at([d.tip[0] - at([0, 0])[0] + 6, d.tip[1] - dy + 18]), 26, 14), 0.6, true);
  s += "</g>";
  s += contour(spline(ats(palmShape.slice(0, 5)), false, 5), 9, 0.85) + contour(spline(ats(palmShape.slice(5, 10)), false, 5), 12);
  s += brush(spline(ats([[438, 412], [474, 398], [514, 390], [556, 392], [594, 402]]), false, 4), 6, 0.55, { overshoot: 0 });
  s += brush(spline(ats([[442, 446], [494, 452], [540, 436], [578, 418]]), false, 4), 5, 0.45, { overshoot: 2 });
  s += brush(spline(ats([[446, 476], [500, 486], [552, 474]]), false, 4), 5, 0.4, { overshoot: 2 });
  s += brush(spline(ats([[588, 440], [558, 484], [552, 544], [562, 596]]), false, 4), 5, 0.5, { overshoot: 2 });

  // The folded fingers, in front.
  for (const d of drawn) if (d.down) s += form(d.down, { deep: true, opacity: 0.45 });

  // The thumb, out to the side, folding in across the fingers as it points.
  const knuckle = polar(at([600, 478]), mix(-48, -150, point), 62);
  const thumb = tube([at([600, 478]), knuckle, polar(knuckle, mix(-30, -172, point), 54)], [52, 44, 34]);
  s += form(thumb, { opacity: 0.45 }) + crease(thumb, 0.55);

  return { svg: s, fingertip: drawn[3].tip };
}

// The tap: rings spreading from the fingertip in red, as far as `amount`, a last ring
// staying where it settles.
function ripple(at, amount, settled) {
  let s = "";
  const ring = (r, width, opacity) => {
    const loop = Array.from({ length: 33 }, (_, k) => { const a = (k / 32) * Math.PI * 2 * 1.06 - 1.9, w = 1 + 0.05 * Math.sin(k * 0.8); return [at[0] + Math.cos(a) * r * w, at[1] + Math.sin(a) * r * w]; });
    return brush(loop, width, opacity, { color: red, wobble: 2.5, shift: 2, overshoot: 0 });
  };
  for (const lag of [0, 0.35]) {
    const t = (amount - lag) / (1 - lag);
    if (t > 0 && t < 1) s += ring(20 + 110 * t, 12 * (1 - t) + 4, 1 - t);
  }
  if (settled > 0) s += `<g opacity="${settled.toFixed(2)}">${ring(54, 14, 1)}${ring(54, 7, 0.7)}</g>`;
  return s;
}

// The timing, in drawings at 12 a second: the open hand rises into the sky, folds to
// point, taps, holds with the tap ringed, and sinks away again, as it began.
const timeline = [];
const below = 900;
const push = (lift, point = 0, tap = 0, ripples = 0, settled = 0) => timeline.push({ lift, point, tap, ripples, settled });
for (let i = 0; i < 2; i++) push(below);
for (let i = 1; i <= 12; i++) push(below * (1 - i / 12) ** 3);
for (let i = 0; i < 4; i++) push(0);
for (let i = 1; i <= 6; i++) push(0, smooth(i / 6));
for (let i = 0; i < 3; i++) push(0, 1);
for (const tap of [0.5, 1, 0.4]) push(0, 1, tap);
for (let i = 1; i <= 10; i++) push(0, 1, 0, i / 10, part(i, 5, 10));
for (let i = 0; i < 20; i++) push(0, 1, 0, 1, 1);
for (let i = 1; i <= 10; i++) push(below * (i / 10) ** 2, 1, 0, 1, 1 - part(i, 0, 4));
for (let i = 0; i < 3; i++) push(below);
const posed = { lift: 0, point: 1, tap: 0, ripples: 1, settled: 1 };

const defs = `<filter id="pencil" x="-5%" y="-5%" width="110%" height="110%" color-interpolation-filters="sRGB">
<feTurbulence type="fractalNoise" baseFrequency="0.9 0.55" numOctaves="3" seed="4" result="grain"/>
<feColorMatrix in="grain" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -2.6 2.05" result="tooth"/>
<feTurbulence type="fractalNoise" baseFrequency="0.035" numOctaves="2" seed="9" result="warp"/>
<feDisplacementMap in="SourceGraphic" in2="warp" scale="5" result="moved"/>
<feComposite in="moved" in2="tooth" operator="in"/>
</filter>
<filter id="paper" x="0" y="0" width="100%" height="100%" color-interpolation-filters="sRGB">
<feTurbulence type="fractalNoise" baseFrequency="0.7" numOctaves="4" seed="21"/>
<feColorMatrix type="matrix" values="0 0 0 0 0.45  0 0 0 0 0.42  0 0 0 0 0.34  0 0 0 0.09 -0.03"/>
</filter>`;


// Takes of the sky, which holds still, that alternate, so its lines boil without every
// frame being new.
const takes = [0, 1, 2].map(() => sky());

function page(frame, index, size) {
  seed = 1000 + Math.floor(index / 2) * 97;
  clips = 0;
  // The hand drawn larger than it's laid out, about the palm, so it fills the square.
  const raised = hand(frame);
  const grow = 1.3, about = [520, 560];
  const tip = raised.fingertip.map((v, k) => about[k] + (v - about[k]) * grow);
  return `<!doctype html><body style="margin:0;background:${paper}"><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="${size}" height="${size}" style="display:block"><defs>${defs}</defs>
<rect width="1024" height="1024" fill="${paper}"/><rect width="1024" height="1024" filter="url(#paper)"/>
<g stroke="none" filter="url(#pencil)">${takes[Math.floor(index / 2) % takes.length]}<g transform="translate(${about[0]} ${about[1]}) scale(${grow}) translate(${-about[0]} ${-about[1]})">${raised.svg}</g>${ripple([tip[0], tip[1] - 14], frame.ripples, frame.settled)}</g></svg></body>`;
}

const work = mkdtempSync(join(tmpdir(), "yubi-sketch-"));
const browser = await chromium.launch();
const tab = await browser.newPage({ viewport: { width: drawnSize, height: drawnSize } });
for (const [index, frame] of timeline.entries()) {
  await tab.setContent(page(frame, index, drawnSize));
  await tab.screenshot({ path: join(work, `${String(index).padStart(4, "0")}.png`) });
}
await tab.setContent(page(posed, 0, drawnSize));
await tab.screenshot({ path: join(work, "still.png") });
await browser.close();

execFileSync("ffmpeg", ["-v", "error", "-y", "-framerate", String(fps), "-i", join(work, "%04d.png"),
  "-vf", `scale=${outputSize}:${outputSize}:flags=lanczos,${deepen},format=yuv420p`, "-r", "24", "-c:v", "libx264", "-profile:v", "high", "-crf", "22", "-preset", "slow",
  "-an", "-movflags", "+faststart", join(site, "assets/yubi-icon-sketch.mp4")]);
execFileSync("ffmpeg", ["-v", "error", "-y", "-i", join(work, "still.png"), "-vf", `scale=${outputSize}:${outputSize}:flags=lanczos,${deepen}`, "-q:v", "2", "-update", "1",
  join(site, "assets/yubi-icon-sketch.jpg")]);
rmSync(work, { recursive: true, force: true });
console.log(`${timeline.length} drawings, ${(timeline.length / fps).toFixed(1)} s. Installed in ${site}.`);
