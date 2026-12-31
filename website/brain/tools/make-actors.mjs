// 홍보 영상의 ㅎ·ㄴ 캐릭터와 글쇠를 입체로 만들어 model/actors.bin.gz에 담습니다. 숫자는 영상(characters.js, lib.js)과 같습니다.
//   node make-actors.mjs
import fs from 'node:fs'; import zlib from 'node:zlib';
const TAU = Math.PI * 2, clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x)), lerp = (a, b, u) => a + (b - a) * u, meshes = {};

// 법선을 구하고 안팎을 맞춥니다.
function finish(name, pos, idx, exact) {
  let volume = 0; const P = (i) => pos.slice(i * 3, i * 3 + 3), cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]], n = new Float64Array(pos.length);
  for (let i = 0; i < idx.length; i += 3) { const [a, b, c] = [P(idx[i]), P(idx[i + 1]), P(idx[i + 2])], k = cross(b, c); volume += a[0] * k[0] + a[1] * k[1] + a[2] * k[2]; }
  if (volume < 0) for (let i = 0; i < idx.length; i += 3) [idx[i + 1], idx[i + 2]] = [idx[i + 2], idx[i + 1]];
  for (let i = 0; i < idx.length; i += 3) { const [a, b, c] = [P(idx[i]), P(idx[i + 1]), P(idx[i + 2])], k = cross(b.map((v, j) => v - a[j]), c.map((v, j) => v - a[j])); for (const v of idx.slice(i, i + 3)) for (let j = 0; j < 3; j++) n[v * 3 + j] += k[j]; }
  const out = Buffer.alloc(pos.length / 3 * 12);
  for (let i = 0; i < pos.length / 3; i++) { if (exact) n.set(exact(...P(i)), i * 3); const l = Math.hypot(n[i * 3], n[i * 3 + 1], n[i * 3 + 2]) || 1; for (let j = 0; j < 3; j++) { out.writeInt16LE(Math.round(pos[i * 3 + j] * 4096), i * 12 + j * 2); out.writeInt8(Math.round(n[i * 3 + j] / l * 127), i * 12 + 8 + j); } }
  meshes[name] = { vertices: out, indices: Buffer.from(Uint16Array.from(idx).buffer), count: idx.length };
}

/* ㅎ 몸 */
const R = 2.3, DEPTH = 2.1, org = (t) => .026 * Math.sin(2 * t + .9) + .018 * Math.sin(3 * t + 2.3) + .011 * Math.sin(5 * t + .4) + .022 * Math.sin(t) - .07 * Math.max(0, Math.sin(t)) ** 5 + .012 * Math.cos(t);
let LIFT = -9; for (let i = 0; i < 720; i++) { const t = i / 720 * TAU; LIFT = Math.max(LIFT, Math.sin(t) * R * (1 + org(t)) - R); }
const HCY = R + LIFT;
{ const N = 104, M = 56, pos = [], idx = []; // 양끝의 점은 살짝 띄워 법선이 뭉치지 않게 합니다.
  for (let j = 0; j <= M; j++) { const p = clamp((j / M - .5) * Math.PI, -1.5695, 1.5695); for (let i = 0; i < N; i++) { const t = i / N * TAU, r = R * (1 + org(t)) * Math.cos(p); pos.push(Math.cos(t) * r, HCY - Math.sin(t) * r, DEPTH * Math.sin(p)); } }
  for (let j = 0; j < M; j++) for (let i = 0; i < N; i++) { const a = j * N + i, b = j * N + (i + 1) % N; idx.push(a, a + N, b, b, a + N, b + N); }
  finish('body-h', pos, idx); }

/* ㅎ 위의 두 획: 가운데를 원점으로 */
function hat(name, A, B, b1, b2, wA, wB, pinch, seed) {
  const S = 34, N = 28, pos = [], idx = [], piv = [(A[0] + B[0]) / 2, (A[1] + B[1]) / 2], dx = B[0] - A[0], dy = B[1] - A[1], L = Math.hypot(dx, dy), nx = -dy / L, ny = dx / L;
  const cen = (s) => { const h = 3 * (1 - s) ** 2 * s * b1 + 3 * (1 - s) * s * s * b2; return [A[0] + dx * s + nx * h, A[1] + dy * s + ny * h]; };
  for (let k = 0; k <= S; k++) {
    const e = -Math.cos(Math.PI * clamp(k / S, .0015, .9985)), half = L / 2, tot = half + (wA + wB) / 2, q = e * tot, over = Math.max(0, Math.abs(q) - half), s = clamp((q + half) / L);
    const w0 = (wA + (wB - wA) * s) * (1 - pinch * Math.sin(Math.PI * s)) * (1 + .035 * Math.sin(TAU * 1.4 * s + seed)), cap = over > 0 ? Math.sqrt(Math.max(0, 1 - (over / ((wA + wB) / 2)) ** 2)) : 1;
    const c = cen(s), c2 = cen(Math.min(1, s + .01)), c1 = cen(Math.max(0, s - .01)); let tx = c2[0] - c1[0], ty = c2[1] - c1[1]; const tl = Math.hypot(tx, ty); tx /= tl; ty /= tl;
    const px = c[0] + tx * over * Math.sign(q), py = c[1] + ty * over * Math.sign(q), wy = w0 * cap, wz = Math.sqrt(Math.max(0, 1 - Math.abs(e) ** 2.4)) * Math.min(tot * .8, w0 * 2.35);
    for (let i = 0; i < N; i++) { const a = i / N * TAU; pos.push(px - ty * wy * Math.cos(a) - piv[0], py + tx * wy * Math.cos(a) - piv[1], wz * Math.sin(a)); }
  }
  for (let k = 0; k < S; k++) for (let i = 0; i < N; i++) { const a = k * N + i, b = k * N + (i + 1) % N; idx.push(a, b, a + N, b, b + N, a + N); }
  finish(name, pos, idx); return piv;
}
const pivots = [hat('hat-0', [-1.156, 4.96], [1.514, 4.92], .25, .23, .46, .48, .03, 1.3), hat('hat-1', [-.656, 6.06], [1.034, 6.10], .21, .19, .46, .44, .04, 4.1)];

/* ㄴ: 둥근 두 획을 부드럽게 이은 겉면 */
const SX = -.98, SB = 1.24, ST = 4.04, SR = 1.225, FA = [-.98, 1.05], FB = [1.17, 1.05], FR = 1.05;
const cap = (x, y, z, ax, ay, bx, by, r) => { const px = x - ax, py = y - ay, vx = bx - ax, vy = by - ay, h = clamp((px * vx + py * vy) / (vx * vx + vy * vy)); return Math.hypot(px - vx * h, py - vy * h, z) - r; };
const nD = (x, y, z) => { const a = cap(x, y, z, SX, SB, SX, ST, SR), b = cap(x, y, z, ...FA, ...FB, FR), k = .3, h = Math.max(k - Math.abs(a - b), 0) / k; return Math.min(a, b) - h * h * k * .25; };
const nGrad = (x, y, z) => { const e = .004, g = [nD(x + e, y, z) - nD(x - e, y, z), nD(x, y + e, z) - nD(x, y - e, z), nD(x, y, z + e) - nD(x, y, z - e)], l = Math.hypot(...g) || 1; return g.map((v) => v / l); };
{ const h = .09, x0 = -2.4, y0 = -.2, z0 = -1.44, nx = 57, ny = 64, nz = 32, V = new Float32Array((nx + 1) * (ny + 1) * (nz + 1)), id = (i, j, k) => i + (nx + 1) * (j + (ny + 1) * k), cell = (i, j, k) => i + nx * (j + ny * k), at = new Map(), pos = [], idx = [];
  for (let k = 0; k <= nz; k++) for (let j = 0; j <= ny; j++) for (let i = 0; i <= nx; i++) V[id(i, j, k)] = nD(x0 + i * h, y0 + j * h, z0 + k * h);
  for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
    const c = Array.from({ length: 8 }, (_, m) => V[id(i + (m & 1), j + (m >> 1 & 1), k + (m >> 2))]), inside = c.filter((v) => v < 0).length; if (!inside || inside === 8) continue; let p = [0, 0, 0], n = 0;
    for (let a = 0; a < 8; a++) for (const b of [1, 2, 4]) if (!(a & b) && (c[a] < 0) !== (c[a | b] < 0)) { const u = c[a] / (c[a] - c[a | b]); p[0] += (a & 1) + (b === 1 ? u : 0); p[1] += (a >> 1 & 1) + (b === 2 ? u : 0); p[2] += (a >> 2) + (b === 4 ? u : 0); n++; }
    p = [x0 + (i + p[0] / n) * h, y0 + (j + p[1] / n) * h, z0 + (k + p[2] / n) * h]; for (let q = 0; q < 3; q++) { const d = nD(...p), g = nGrad(...p); p = p.map((v, r) => v - g[r] * d); }
    at.set(cell(i, j, k), pos.length / 3); pos.push(...p);
  }
  for (let k = 1; k < nz; k++) for (let j = 1; j < ny; j++) for (let i = 1; i < nx; i++) for (const [a, b, c, q] of [[1, 0, 0, [[0, -1, -1], [0, 0, -1], [0, 0, 0], [0, -1, 0]]], [0, 1, 0, [[-1, 0, -1], [-1, 0, 0], [0, 0, 0], [0, 0, -1]]], [0, 0, 1, [[-1, -1, 0], [0, -1, 0], [0, 0, 0], [-1, 0, 0]]]]) {
    const v0 = V[id(i, j, k)], v1 = V[id(i + a, j + b, k + c)]; if ((v0 < 0) === (v1 < 0)) continue; const f = q.map((o) => at.get(cell(i + o[0], j + o[1], k + o[2]))); if (f.includes(undefined)) continue;
    if (v0 < 0) idx.push(f[0], f[1], f[2], f[0], f[2], f[3]); else idx.push(f[0], f[2], f[1], f[0], f[3], f[2]);
  }
  finish('body-n', pos, idx, nGrad); }

/* 글쇠: 둥근 네모를 쌓고 윗면을 조금 팝니다. */
{ const rrect = (w, d, r, seg = 7) => { const o = [], hx = w / 2 - r, hz = d / 2 - r; [[hx, hz, 0], [-hx, hz, 1], [-hx, -hz, 2], [hx, -hz, 3]].forEach(([cx, cz, q]) => { for (let i = 0; i <= seg; i++) { const a = (q + i / seg) * Math.PI / 2; o.push([cx + Math.cos(a) * r, cz + Math.sin(a) * r]); } }); return o; };
  const w = 5.5, d = 4.7, h = 1.9, taper = .42, r = .62, bev = .36, dish = .1, wt = w - 2 * taper, dt = d - 2 * taper, rings = [], add = (y, W, D, q) => rings.push(rrect(W, D, Math.min(q, W / 2 - .001, D / 2 - .001)).map((p) => [p[0], y, p[1]]));
  add(0, w - .12, d - .12, r); add(.08, w, d, r); for (let i = 1; i <= 3; i++) { const u = i / 4; add(lerp(.08, h - bev, u), lerp(w, wt, u), lerp(d, dt, u), r); }
  for (let i = 0; i <= 6; i++) { const a = i / 6 * Math.PI / 2, ins = bev * (1 - Math.cos(a)); add(h - bev + bev * Math.sin(a), wt - 2 * ins, dt - 2 * ins, Math.max(.05, r - ins)); }
  for (let i = 1; i <= 7; i++) { const s = 1 - i / 7.05; rings.push(rrect(wt - 2 * bev, dt - 2 * bev, Math.max(.05, r - bev)).map((p) => [p[0] * s, h - dish * (1 - s * s), p[1] * s])); }
  const n = rings[0].length, pos = rings.flat(2), idx = []; for (let k = 0; k < rings.length - 1; k++) for (let i = 0; i < n; i++) { const a = k * n + i, b = k * n + (i + 1) % n; idx.push(a, a + n, b, b, a + n, b + n); }
  const c = pos.length / 3; pos.push(0, 0, 0); for (let i = 0; i < n; i++) idx.push(c, i, (i + 1) % n); finish('cap', pos, idx); }

/* 눈: 겉선만 담고, 몸 겉면에 붙이는 일은 셰이더가 합니다. */
const EYES = {
  'eye-h0': ['M0 0 C6.938 6.465 10.797 16.341 15.062 24.688 C18.842 32.028 22.66 39.328 26.75 46.5 C36.805 64.232 36.805 64.232 35.75 70.562 C34.011 75.231 31.809 79.548 27.75 82.562 C21.874 84.936 16.681 85.177 10.828 82.773 C4.363 79.375 1.285 74.067 -1.973 67.777 C-2.315 67.128 -2.657 66.478 -3.01 65.808 C-4.115 63.708 -5.214 61.604 -6.312 59.5 C-7.832 56.608 -9.355 53.718 -10.879 50.828 C-11.254 50.116 -11.628 49.404 -12.014 48.671 C-15.62 41.833 -19.338 35.059 -23.114 28.314 C-23.519 27.585 -23.925 26.856 -24.344 26.105 C-24.691 25.487 -25.039 24.868 -25.396 24.231 C-27.503 20.113 -27.831 16.088 -27.25 11.562 C-25.126 5.18 -21.801 1.693 -16.062 -1.75 C-10.489 -3.112 -5.206 -2.303 0 0 Z', 576.25, 579.4375, 60.6, 437.6, 964],
  'eye-h1': ['M0 0 C5.297 3.716 8.227 8.754 10.957 14.492 C11.284 15.162 11.61 15.831 11.947 16.521 C13.105 18.903 14.25 21.291 15.395 23.68 C16.385 25.729 17.376 27.779 18.367 29.828 C20.951 35.178 23.512 40.539 26.066 45.903 C27.184 48.24 28.317 50.567 29.461 52.891 C33.034 60.277 35.626 66.021 33.332 74.242 C31.048 80.227 27.7 84.25 22.27 87.617 C16.227 89.725 9.626 89.835 3.609 87.684 C-7.805 81.606 -12.205 67.616 -17.543 56.43 C-18.567 54.295 -19.592 52.16 -20.618 50.026 C-21.291 48.625 -21.964 47.222 -22.635 45.82 C-24.262 42.427 -25.914 39.052 -27.629 35.703 C-27.951 35.072 -28.272 34.442 -28.604 33.793 C-29.479 32.085 -30.363 30.381 -31.248 28.678 C-33.914 22.791 -34.476 17.488 -32.355 11.367 C-31.795 10.127 -31.214 8.897 -30.605 7.68 C-30.214 6.793 -29.822 5.906 -29.418 4.992 C-21.754 -4.786 -10.387 -5.135 0 0 Z', 497.60546875, 592.3203125, 53.8, 437.6, 964],
  'eye-n0': ['M0 0 C8.361 6.489 9.17 16.949 11.016 26.883 C11.211 27.917 11.407 28.952 11.608 30.018 C12.017 32.188 12.422 34.359 12.825 36.53 C13.442 39.843 14.071 43.153 14.701 46.463 C15.098 48.582 15.495 50.701 15.891 52.82 C16.078 53.803 16.266 54.785 16.459 55.797 C18.169 65.11 18.36 72.083 13.754 80.652 C9.628 84.884 5.726 86.493 -0.121 86.965 C-5.706 86.786 -10.225 84.781 -14.496 81.215 C-21.574 73.263 -21.921 57.702 -23.89 47.462 C-24.433 44.656 -24.991 41.854 -25.549 39.051 C-30.488 13.742 -30.488 13.742 -25.508 5.336 C-18.997 -3.352 -9.33 -5.598 0 0 Z', 869.24609375, 506.34765625, 80.1, 890, 954],
  'eye-n1': ['M0 0 C9.31 6.519 10.184 18.421 12.082 28.848 C12.28 29.922 12.478 30.996 12.682 32.103 C13.095 34.359 13.505 36.615 13.912 38.872 C14.534 42.309 15.177 45.741 15.82 49.174 C16.221 51.377 16.621 53.581 17.02 55.785 C17.212 56.801 17.405 57.817 17.603 58.864 C19.077 67.226 19.501 74.839 14.785 82.25 C10.941 86.842 6.846 89.665 0.805 90.535 C-5.435 90.813 -10.204 88.986 -14.965 84.875 C-19.58 79.49 -20.966 74.801 -22.188 67.961 C-22.356 67.062 -22.525 66.163 -22.698 65.236 C-23.234 62.368 -23.756 59.496 -24.277 56.625 C-24.631 54.717 -24.986 52.81 -25.342 50.902 C-26.172 46.44 -26.989 41.975 -27.801 37.509 C-28.157 35.565 -28.524 33.622 -28.893 31.679 C-30.546 22.946 -32.214 13.972 -27.484 5.934 C-20.619 -3.17 -9.918 -5.679 0 0 Z', 801.21484375, 508.75, 83.4, 890, 954],
};
const eyes = {};
for (const [name, [d, tx, ty, angle, gx, gy]] of Object.entries(EYES)) {
  const n = d.match(/-?\d+(\.\d+)?/g).map(Number), out = []; let p = [n[0], n[1]];
  for (let i = 2; i + 5 < n.length; i += 6) { const [x1, y1, x2, y2, x, y] = n.slice(i, i + 6), S = Math.hypot(x - p[0], y - p[1]) > 12 ? 6 : 2; for (let s = 1; s <= S; s++) { const u = s / S, v = 1 - u; out.push([v ** 3 * p[0] + 3 * v * v * u * x1 + 3 * v * u * u * x2 + u ** 3 * x, v ** 3 * p[1] + 3 * v * v * u * y1 + 3 * v * u * u * y2 + u ** 3 * y]); } p = [x, y]; }
  const P = out.map(([x, y]) => [(x + tx - gx) / 100, -(y + ty - gy) / 100]), xs = P.map((q) => q[0]), ys = P.map((q) => q[1]), c = [(Math.min(...xs) + Math.max(...xs)) / 2, (Math.min(...ys) + Math.max(...ys)) / 2], a = -angle * Math.PI / 180, K = 6, m = P.length;
  const v = Buffer.alloc((K + 1) * m * 12), idx = []; let j = 0;
  for (let k = 0; k <= K; k++) for (const [x, y] of P) { const u = (x - c[0]) * Math.cos(a) + (y - c[1]) * Math.sin(a), w = -(x - c[0]) * Math.sin(a) + (y - c[1]) * Math.cos(a), o = j++ * 12; v.writeInt16LE(Math.round(u * 4096), o); v.writeInt16LE(Math.round(w * 4096), o + 2); v.writeInt16LE(Math.round(k / K * 4096), o + 4); }
  for (let k = 0; k < K; k++) for (let i = 0; i < m; i++) { const q = k * m + i, r = k * m + (i + 1) % m; idx.push(q, r, q + m, r, r + m, q + m); }
  meshes[name] = { vertices: v, indices: Buffer.from(Uint16Array.from(idx).buffer), count: idx.length }; eyes[name] = [...c, Math.cos(a), Math.sin(a)];
}

const parts = [], info = {}; let vertex = 0, index = 0; const total = Object.values(meshes).reduce((s, m) => s + m.vertices.length, 0);
for (const [name, m] of Object.entries(meshes)) { info[name] = { first: index, count: m.count, base: vertex / 12 }; vertex += m.vertices.length; index += m.count; }
const head = Buffer.from(JSON.stringify({ info, eyes, pivots, lift: LIFT, bytes: total }).padEnd(1400)), size = Buffer.alloc(4); size.writeUInt32LE(head.length);
// 색인은 메시마다 처음 꼭짓점을 더해 하나로 잇습니다.
for (const [name, m] of Object.entries(meshes)) { const i = new Uint16Array(m.indices.buffer, m.indices.byteOffset, m.count); for (let k = 0; k < i.length; k++) i[k] += info[name].base; parts.push(Buffer.from(i.buffer, i.byteOffset, i.byteLength)); }
fs.writeFileSync(new URL('../model/actors.bin.gz', import.meta.url), zlib.gzipSync(Buffer.concat([size, head, ...Object.values(meshes).map((m) => m.vertices), ...parts]), { level: 9 }));
console.log('vertices', total / 12, 'triangles', index / 3, JSON.stringify(info).length, fs.statSync(new URL('../model/actors.bin.gz', import.meta.url)).size, 'bytes', LIFT);
