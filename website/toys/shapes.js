// Geometry for every object on the page. Meshes are plain { pos, nrm, idx } arrays; no 3D library.
import { lerp } from './math.js';

export const len = (x, y, z = 0) => Math.sqrt(x * x + y * y + z * z); // Math.hypot is several times slower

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
  const X = nx + 1, Y = ny + 1, V = new Float32Array(X * Y * (nz + 1)), vm = new Int32Array(nx * ny * nz).fill(-1), pos = [], idx = [], e = .004;
  for (let k = 0, q = 0; k <= nz; k++) for (let j = 0; j <= ny; j++) for (let i = 0; i <= nx; i++) V[q++] = sdf(x0 + i * h, y0 + j * h, z0 + k * h);
  const corner = [0, 1, 2, 3, 4, 5, 6, 7].map((m) => (m & 1) + X * ((m >> 1 & 1) + Y * (m >> 2)));
  for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
    const v = i + X * (j + Y * k); let s = 0; for (let m = 0; m < 8; m++) if (V[v + corner[m]] < 0) s++;
    if (s === 0 || s === 8) continue; let x = 0, y = 0, z = 0, n = 0;
    for (let a = 0; a < 8; a++) for (let b = 1; b < 8; b *= 2) {
      if (a & b) continue; const ca = V[v + corner[a]], cb = V[v + corner[a | b]]; if ((ca < 0) === (cb < 0)) continue;
      const u = ca / (ca - cb); x += (a & 1) + (b === 1 ? u : 0); y += (a >> 1 & 1) + (b === 2 ? u : 0); z += (a >> 2) + (b === 4 ? u : 0); n++;
    }
    x = x0 + (i + x / n) * h; y = y0 + (j + y / n) * h; z = z0 + (k + z / n) * h;
    for (let q = 0; q < 3; q++) { const d = sdf(x, y, z), gx = sdf(x + e, y, z) - sdf(x - e, y, z), gy = sdf(x, y + e, z) - sdf(x, y - e, z), gz = sdf(x, y, z + e) - sdf(x, y, z - e), l = Math.sqrt(gx * gx + gy * gy + gz * gz) || 1; x -= gx / l * d; y -= gy / l * d; z -= gz / l * d; }
    vm[i + nx * (j + ny * k)] = pos.length / 3; pos.push(x, y, z);
  }
  // Each sign change along a grid edge becomes a quad between the four cells around it.
  const C = [1, nx, nx * ny], around = [[1, 2], [2, 0], [0, 1]].map(([p, q]) => [-C[p] - C[q], -C[q], 0, -C[p]]);
  for (let k = 1; k < nz; k++) for (let j = 1; j < ny; j++) for (let i = 1; i < nx; i++) {
    const v = i + X * (j + Y * k), c = i + nx * (j + ny * k), inside = V[v] < 0;
    for (let a = 0; a < 3; a++) {
      if (inside === V[v + [1, X, X * Y][a]] < 0) continue; const [p, q, r, s] = around[a].map((o) => vm[c + o]); if (p < 0 || q < 0 || r < 0 || s < 0) continue;
      if (inside) idx.push(p, q, r, p, r, s); else idx.push(p, r, q, p, s, r);
    }
  }
  return orient(pos, idx);
}
// An inflated heart, 2 units wide before scaling.
export function heart() {
  const d2 = (x, y) => { x = Math.abs(x); if (y + x > 1) return len(x - .25, y - .75) - Math.SQRT2 / 4; const m = .5 * Math.max(x + y, 0); return Math.sqrt(Math.min(x * x + (y - 1) ** 2, (x - m) ** 2 + (y - m) ** 2)) * Math.sign(x - y); };
  const r = .3, f = (x, y, z) => len(Math.max(d2(x, y) + r * .8, 0), z) - r;
  return nets(f, [-.95, -.35, -.42], [54, 48, 24], .0355);
}

