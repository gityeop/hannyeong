// Geometry for every object on the page. Meshes are plain { pos, nrm, idx } arrays; no 3D library.
import { lerp } from './math.js';

export function computeNormals(g) {
  const { pos, idx } = g, n = g.nrm || (g.nrm = new Float32Array(pos.length)); n.fill(0);
  for (let i = 0; i < idx.length; i += 3) {
    const a = idx[i] * 3, b = idx[i + 1] * 3, c = idx[i + 2] * 3;
    const ux = pos[b] - pos[a], uy = pos[b + 1] - pos[a + 1], uz = pos[b + 2] - pos[a + 2], vx = pos[c] - pos[a], vy = pos[c + 1] - pos[a + 1], vz = pos[c + 2] - pos[a + 2];
    const x = uy * vz - uz * vy, y = uz * vx - ux * vz, z = ux * vy - uy * vx;
    n[a] += x; n[a + 1] += y; n[a + 2] += z; n[b] += x; n[b + 1] += y; n[b + 2] += z; n[c] += x; n[c + 1] += y; n[c + 2] += z;
  }
  for (let i = 0; i < n.length; i += 3) { const l = Math.hypot(n[i], n[i + 1], n[i + 2]) || 1; n[i] /= l; n[i + 1] /= l; n[i + 2] /= l; }
  return g;
}
// Make a closed mesh wind outward, then light it.
export function orient(pos, idx) {
  const g = { pos: pos instanceof Float32Array ? pos : new Float32Array(pos), idx: new Uint32Array(idx) }, p = g.pos, q = g.idx; let v = 0;
  for (let i = 0; i < q.length; i += 3) { const a = q[i] * 3, b = q[i + 1] * 3, c = q[i + 2] * 3; v += p[a] * (p[b + 1] * p[c + 2] - p[b + 2] * p[c + 1]) - p[a + 1] * (p[b] * p[c + 2] - p[b + 2] * p[c]) + p[a + 2] * (p[b] * p[c + 1] - p[b + 1] * p[c]); }
  if (v < 0) for (let i = 0; i < q.length; i += 3) { const b = q[i + 1]; q[i + 1] = q[i + 2]; q[i + 2] = b; }
  return computeNormals(g);
}

function rrect(w, d, r, seg) {
  const o = [], hx = w / 2 - r, hz = d / 2 - r;
  [[hx, hz], [-hx, hz], [-hx, -hz], [hx, -hz]].forEach(([cx, cz], q) => { for (let i = 0; i <= seg; i++) { const a = (q + i / seg) * Math.PI / 2; o.push([cx + Math.cos(a) * r, cz + Math.sin(a) * r]); } });
  return o;
}
function loft(rings, cap) {
  const n = rings[0].length, pos = rings.flat(2), idx = [];
  for (let k = 0; k < rings.length - 1; k++) for (let i = 0; i < n; i++) { const a = k * n + i, b = k * n + (i + 1) % n; idx.push(a, a + n, b, b, a + n, b + n); }
  const c0 = pos.length / 3; pos.push(...cap[0]); for (let i = 0; i < n; i++) idx.push(c0, i, (i + 1) % n);
  if (cap[1]) { const c1 = pos.length / 3, l = (rings.length - 1) * n; pos.push(...cap[1]); for (let i = 0; i < n; i++) idx.push(c1, l + (i + 1) % n, l + i); }
  return orient(pos, idx);
}
// Keycap: stacked rounded rectangles with a sculpted dish on top. y is up, the base sits at 0.
export function keycap(w, d, h, { taper = .16, r = .34, bev = .2, dish = .07, seg = 7 } = {}) {
  const rings = [], wt = w - 2 * taper, dt = d - 2 * taper, rt = r * 1.05;
  const add = (y, W, D, R) => rings.push(rrect(W, D, Math.min(R, W / 2 - .001, D / 2 - .001), seg).map((p) => [p[0], y, p[1]]));
  add(0, w - .06, d - .06, r); add(.05, w, d, r);
  for (let i = 1; i <= 3; i++) { const u = i / 4; add(lerp(.05, h - bev, u), lerp(w, wt, u), lerp(d, dt, u), lerp(r, rt, u)); }
  for (let i = 0; i <= 6; i++) { const a = i / 6 * Math.PI / 2, ins = bev * (1 - Math.cos(a)); add(h - bev + bev * Math.sin(a), wt - 2 * ins, dt - 2 * ins, Math.max(.05, rt - ins)); }
  const W = wt - 2 * bev, D = dt - 2 * bev;
  for (let i = 1; i <= 7; i++) { const s = 1 - i / 7.05; rings.push(rrect(W, D, Math.max(.05, rt - bev), seg).map((p) => [p[0] * s, h - dish * (1 - s * s), p[1] * s])); }
  return loft(rings, [[0, 0, 0]]);
}
// Rounded slab centred on the origin, facing +z. r rounds the outline, bev rounds the edge.
export function slab(w, h, d, r, bev, seg = 8) {
  const rings = [], add = (z, ins) => rings.push(rrect(w - 2 * ins, h - 2 * ins, Math.max(.01, r - ins), seg).map((p) => [p[0], p[1], z]));
  const z = d / 2 - bev, B = 6;
  add(-d / 2, bev + .04);
  for (let i = 0; i <= B; i++) { const a = i / B * Math.PI / 2; add(-z - bev * Math.cos(a), bev * (1 - Math.sin(a))); }
  for (let i = 0; i <= B; i++) { const a = i / B * Math.PI / 2; add(z + bev * Math.sin(a), bev * (1 - Math.cos(a))); }
  add(d / 2, bev + .04);
  return loft(rings, [[0, 0, -d / 2], [0, 0, d / 2]]);
}

// Surface nets over a distance function, then Newton steps onto the surface.
export function nets(sdf, [x0, y0, z0], [nx, ny, nz], h) {
  const grad = (x, y, z) => { const e = .004, g = [sdf(x + e, y, z) - sdf(x - e, y, z), sdf(x, y + e, z) - sdf(x, y - e, z), sdf(x, y, z + e) - sdf(x, y, z - e)], l = Math.hypot(...g) || 1; return g.map((v) => v / l); };
  const V = new Float32Array((nx + 1) * (ny + 1) * (nz + 1)), id = (i, j, k) => i + (nx + 1) * (j + (ny + 1) * k), cell = (i, j, k) => i + nx * (j + ny * k);
  for (let k = 0; k <= nz; k++) for (let j = 0; j <= ny; j++) for (let i = 0; i <= nx; i++) V[id(i, j, k)] = sdf(x0 + i * h, y0 + j * h, z0 + k * h);
  const vm = new Map(), pos = [], idx = [], c = new Float32Array(8);
  for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
    let s = 0; for (let m = 0; m < 8; m++) { c[m] = V[id(i + (m & 1), j + (m >> 1 & 1), k + (m >> 2))]; if (c[m] < 0) s++; }
    if (s === 0 || s === 8) continue; let p = [0, 0, 0], n = 0;
    for (let a = 0; a < 8; a++) for (const b of [1, 2, 4]) if (!(a & b) && (c[a] < 0) !== (c[a | b] < 0)) { const u = c[a] / (c[a] - c[a | b]); p[0] += (a & 1) + (b === 1 ? u : 0); p[1] += (a >> 1 & 1) + (b === 2 ? u : 0); p[2] += (a >> 2) + (b === 4 ? u : 0); n++; }
    p = [x0 + (i + p[0] / n) * h, y0 + (j + p[1] / n) * h, z0 + (k + p[2] / n) * h];
    for (let q = 0; q < 3; q++) { const d = sdf(...p), g = grad(...p); p = p.map((v, r) => v - g[r] * d); }
    vm.set(cell(i, j, k), pos.length / 3); pos.push(...p);
  }
  const quads = [[1, 0, 0, [[0, -1, -1], [0, 0, -1], [0, 0, 0], [0, -1, 0]]], [0, 1, 0, [[-1, 0, -1], [-1, 0, 0], [0, 0, 0], [0, 0, -1]]], [0, 0, 1, [[-1, -1, 0], [0, -1, 0], [0, 0, 0], [-1, 0, 0]]]];
  for (let k = 1; k < nz; k++) for (let j = 1; j < ny; j++) for (let i = 1; i < nx; i++) {
    const v0 = V[id(i, j, k)];
    for (const [a, b, e, q] of quads) {
      const v1 = V[id(i + a, j + b, k + e)]; if ((v0 < 0) === (v1 < 0)) continue;
      const f = q.map((o) => vm.get(cell(i + o[0], j + o[1], k + o[2]))); if (f.some((x) => x === undefined)) continue;
      if (v0 < 0) idx.push(f[0], f[1], f[2], f[0], f[2], f[3]); else idx.push(f[0], f[2], f[1], f[0], f[3], f[2]);
    }
  }
  return orient(pos, idx);
}
// An inflated heart, 2 units wide before scaling.
export function heart() {
  const d2 = (x, y) => { x = Math.abs(x); if (y + x > 1) return Math.hypot(x - .25, y - .75) - Math.SQRT2 / 4; const m = .5 * Math.max(x + y, 0); return Math.sqrt(Math.min(x * x + (y - 1) ** 2, (x - m) ** 2 + (y - m) ** 2)) * Math.sign(x - y); };
  const r = .3, f = (x, y, z) => Math.hypot(Math.max(d2(x, y) + r * .8, 0), z) - r;
  return nets(f, [-.95, -.35, -.42], [54, 48, 24], .0355);
}

