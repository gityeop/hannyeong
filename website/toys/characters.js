// ㅎ and ㄴ, ported from the promo film's characters.js: same outlines, same numbers, without the 3D library.
import { TAU, clamp, bump } from './math.js';
import { orient, computeNormals, nets } from './shapes.js';

const EYES = { hR: { d: 'M0 0 C6.938 6.465 10.797 16.341 15.062 24.688 C18.842 32.028 22.66 39.328 26.75 46.5 C36.805 64.232 36.805 64.232 35.75 70.562 C34.011 75.231 31.809 79.548 27.75 82.562 C21.874 84.936 16.681 85.177 10.828 82.773 C4.363 79.375 1.285 74.067 -1.973 67.777 C-2.315 67.128 -2.657 66.478 -3.01 65.808 C-4.115 63.708 -5.214 61.604 -6.312 59.5 C-7.832 56.608 -9.355 53.718 -10.879 50.828 C-11.254 50.116 -11.628 49.404 -12.014 48.671 C-15.62 41.833 -19.338 35.059 -23.114 28.314 C-23.519 27.585 -23.925 26.856 -24.344 26.105 C-24.691 25.487 -25.039 24.868 -25.396 24.231 C-27.503 20.113 -27.831 16.088 -27.25 11.562 C-25.126 5.18 -21.801 1.693 -16.062 -1.75 C-10.489 -3.112 -5.206 -2.303 0 0 Z', tx: 576.25, ty: 579.4375, a: 60.6 },
  hL: { d: 'M0 0 C5.297 3.716 8.227 8.754 10.957 14.492 C11.284 15.162 11.61 15.831 11.947 16.521 C13.105 18.903 14.25 21.291 15.395 23.68 C16.385 25.729 17.376 27.779 18.367 29.828 C20.951 35.178 23.512 40.539 26.066 45.903 C27.184 48.24 28.317 50.567 29.461 52.891 C33.034 60.277 35.626 66.021 33.332 74.242 C31.048 80.227 27.7 84.25 22.27 87.617 C16.227 89.725 9.626 89.835 3.609 87.684 C-7.805 81.606 -12.205 67.616 -17.543 56.43 C-18.567 54.295 -19.592 52.16 -20.618 50.026 C-21.291 48.625 -21.964 47.222 -22.635 45.82 C-24.262 42.427 -25.914 39.052 -27.629 35.703 C-27.951 35.072 -28.272 34.442 -28.604 33.793 C-29.479 32.085 -30.363 30.381 -31.248 28.678 C-33.914 22.791 -34.476 17.488 -32.355 11.367 C-31.795 10.127 -31.214 8.897 -30.605 7.68 C-30.214 6.793 -29.822 5.906 -29.418 4.992 C-21.754 -4.786 -10.387 -5.135 0 0 Z', tx: 497.60546875, ty: 592.3203125, a: 53.8 },
  nR: { d: 'M0 0 C8.361 6.489 9.17 16.949 11.016 26.883 C11.211 27.917 11.407 28.952 11.608 30.018 C12.017 32.188 12.422 34.359 12.825 36.53 C13.442 39.843 14.071 43.153 14.701 46.463 C15.098 48.582 15.495 50.701 15.891 52.82 C16.078 53.803 16.266 54.785 16.459 55.797 C18.169 65.11 18.36 72.083 13.754 80.652 C9.628 84.884 5.726 86.493 -0.121 86.965 C-5.706 86.786 -10.225 84.781 -14.496 81.215 C-21.574 73.263 -21.921 57.702 -23.89 47.462 C-24.433 44.656 -24.991 41.854 -25.549 39.051 C-30.488 13.742 -30.488 13.742 -25.508 5.336 C-18.997 -3.352 -9.33 -5.598 0 0 Z', tx: 869.24609375, ty: 506.34765625, a: 80.1 },
  nL: { d: 'M0 0 C9.31 6.519 10.184 18.421 12.082 28.848 C12.28 29.922 12.478 30.996 12.682 32.103 C13.095 34.359 13.505 36.615 13.912 38.872 C14.534 42.309 15.177 45.741 15.82 49.174 C16.221 51.377 16.621 53.581 17.02 55.785 C17.212 56.801 17.405 57.817 17.603 58.864 C19.077 67.226 19.501 74.839 14.785 82.25 C10.941 86.842 6.846 89.665 0.805 90.535 C-5.435 90.813 -10.204 88.986 -14.965 84.875 C-19.58 79.49 -20.966 74.801 -22.188 67.961 C-22.356 67.062 -22.525 66.163 -22.698 65.236 C-23.234 62.368 -23.756 59.496 -24.277 56.625 C-24.631 54.717 -24.986 52.81 -25.342 50.902 C-26.172 46.44 -26.989 41.975 -27.801 37.509 C-28.157 35.565 -28.524 33.622 -28.893 31.679 C-30.546 22.946 -32.214 13.972 -27.484 5.934 C-20.619 -3.17 -9.918 -5.679 0 0 Z', tx: 801.21484375, ty: 508.75, a: 83.4 } };


const deg = Math.PI / 180, R = 2.3, DEPTH = 2.1;

function eyeOutline(e, gx, gy) {
  const n = e.d.match(/-?\d+(\.\d+)?/g).map(Number); let p = [n[0], n[1]]; const out = [];
  for (let i = 2; i + 5 < n.length; i += 6) {
    const [x1, y1, x2, y2, x, y] = n.slice(i, i + 6), S = Math.hypot(x - p[0], y - p[1]) > 12 ? 8 : 2;
    for (let s = 1; s <= S; s++) { const u = s / S, v = 1 - u; out.push([v * v * v * p[0] + 3 * v * v * u * x1 + 3 * v * u * u * x2 + u * u * u * x, v * v * v * p[1] + 3 * v * v * u * y1 + 3 * v * u * u * y2 + u * u * u * y]); }
    p = [x, y];
  }
  const P = out.map(([x, y]) => [(x + e.tx - gx) / 100, -(y + e.ty - gy) / 100]), xs = P.map((q) => q[0]), ys = P.map((q) => q[1]);
  const c = [(Math.min(...xs) + Math.max(...xs)) / 2, (Math.min(...ys) + Math.max(...ys)) / 2];
  return { pts: P.map((q) => [q[0] - c[0], q[1] - c[1]]), c, a: -e.a * deg };
}
class Eye {
  constructor(e, gx, gy, surf) {
    this.o = eyeOutline(e, gx, gy); this.surf = surf; const n = this.o.pts.length, K = this.K = 7, idx = [];
    for (let k = 0; k < K; k++) for (let i = 0; i < n; i++) { const a = k * n + i, b = k * n + (i + 1) % n; idx.push(a, b, a + n, b, b + n, a + n); }
    this.mesh = { pos: new Float32Array((K + 1) * n * 3), idx: new Uint32Array(idx), version: 0 };
  }
  update(open, lx, ly, deform) {
    const { pts, c, a } = this.o, ca = Math.cos(a), sa = Math.sin(a), out = this.mesh.pos, X0 = c[0] + lx, Y0 = c[1] + ly, q = { x: 0, y: 0, z: 0 }; let j = 0;
    for (let k = 0; k <= this.K; k++) {
      const rho = k / this.K, h = k === this.K ? -.05 : .012 + .055 * Math.sqrt(1 - rho * rho * .98) * Math.min(1, .35 + .65 * open);
      for (const [px, py] of pts) { // squash along the eye's long axis when blinking
        const u = (px * ca + py * sa) * open * rho, v = (-px * sa + py * ca) * rho;
        q.x = X0 + u * ca - v * sa; q.y = Y0 + u * sa + v * ca; q.z = this.surf(q.x, q.y) + h; if (deform) deform(q);
        out[j++] = q.x; out[j++] = q.y; out[j++] = q.z;
      }
    }
    computeNormals(this.mesh); this.mesh.version++;
  }
}

/* ㅎ */
const org = (th) => .026 * Math.sin(2 * th + .9) + .018 * Math.sin(3 * th + 2.3) + .011 * Math.sin(5 * th + .4) + .022 * Math.sin(th) - .07 * Math.max(0, Math.sin(th)) ** 5 + .012 * Math.cos(th);
const hr = (th) => R * (1 + org(th));
let LIFT = -9; for (let i = 0; i < 720; i++) { const th = i / 720 * TAU; LIFT = Math.max(LIFT, Math.sin(th) * hr(th) - R); }
const hCY = R + LIFT;
const hSurf = (x, y) => { const dy = hCY - y, q = Math.hypot(x, dy) / hr(Math.atan2(dy, x)); return DEPTH * Math.sqrt(Math.max(.0001, 1 - q * q)); };
function hBody() {
  const N = 112, M = 60, pos = [], idx = [];
  for (let j = 0; j <= M; j++) { const ph = (j / M - .5) * Math.PI; for (let i = 0; i < N; i++) { const th = i / N * TAU, r = hr(th) * Math.max(1e-3, Math.cos(ph)); pos.push(Math.cos(th) * r, hCY - Math.sin(th) * r, DEPTH * Math.sin(ph)); } }
  for (let j = 0; j < M; j++) for (let i = 0; i < N; i++) { const a = j * N + i, b = j * N + (i + 1) % N; idx.push(a, a + N, b, b, a + N, b + N); }
  return orient(pos, idx);
}
class Hat {
  constructor(A, B, b1, b2, wA, wB, pinch, seed) {
    Object.assign(this, { A, B, b1, b2, wA, wB, pinch, seed }); const S = this.S = 30, N = this.N = 28, idx = [];
    for (let k = 0; k < S; k++) for (let i = 0; i < N; i++) { const a = k * N + i, b = k * N + (i + 1) % N; idx.push(a, b, a + N, b, b + N, a + N); }
    this.piv = [(A[0] + B[0]) / 2, (A[1] + B[1]) / 2]; this.mesh = { pos: new Float32Array((S + 1) * N * 3), idx: new Uint32Array(idx), version: 0 }; this.build(0);
    const g = orient(this.mesh.pos, idx); this.mesh.idx = g.idx; this.mesh.nrm = g.nrm;
  }
  build(bend) {
    if (this.last !== undefined && Math.abs(bend - this.last) < 1e-3) return; this.last = bend;
    const { A, B, S, N } = this, P = this.mesh.pos, dx = B[0] - A[0], dy = B[1] - A[1], L = Math.hypot(dx, dy), nx = -dy / L, ny = dx / L, b1 = this.b1 + bend, b2 = this.b2 + bend * .8; let j = 0;
    const cen = (s) => { const h = 3 * (1 - s) * (1 - s) * s * b1 + 3 * (1 - s) * s * s * b2; return [A[0] + dx * s + nx * h, A[1] + dy * s + ny * h]; };
    for (let k = 0; k <= S; k++) {
      const e = -Math.cos(Math.PI * k / S), half = L / 2, tot = half + (this.wA + this.wB) / 2, q = e * tot, over = Math.max(0, Math.abs(q) - half), s = clamp((q + half) / L);
      const w0 = (this.wA + (this.wB - this.wA) * s) * (1 - this.pinch * Math.sin(Math.PI * s)) * (1 + .035 * Math.sin(TAU * 1.4 * s + this.seed)), capw = over > 0 ? Math.sqrt(Math.max(0, 1 - (over / ((this.wA + this.wB) / 2)) ** 2)) : 1;
      const c = cen(s), c2 = cen(Math.min(1, s + .01)), c1 = cen(Math.max(0, s - .01)); let tx = c2[0] - c1[0], ty = c2[1] - c1[1]; const tl = Math.hypot(tx, ty); tx /= tl; ty /= tl;
      const px = c[0] + tx * over * Math.sign(q), py = c[1] + ty * over * Math.sign(q), wy = w0 * capw, wz = Math.sqrt(Math.max(0, 1 - Math.abs(e) ** 2.4)) * Math.min(tot * .8, w0 * 2.35);
      for (let i = 0; i < N; i++) { const a = i / N * TAU, ca = Math.cos(a); P[j++] = px - ty * wy * ca - this.piv[0]; P[j++] = py + tx * wy * ca - this.piv[1]; P[j++] = wz * Math.sin(a); }
    }
    computeNormals(this.mesh); this.mesh.version++;
  }
}

/* ㄴ: smooth union of two round strokes */
const SX = -.98, SB = 1.24, ST = 4.04, SR = 1.225, FA = [-.98, 1.05], FB = [1.17, 1.05], FR = 1.05;
const capD = (x, y, z, ax, ay, bx, by, r) => { const px = x - ax, py = y - ay, vx = bx - ax, vy = by - ay, h = clamp((px * vx + py * vy) / (vx * vx + vy * vy)); return Math.hypot(px - vx * h, py - vy * h, z) - r; };
const nD = (x, y, z) => { const a = capD(x, y, z, SX, SB, SX, ST, SR), b = capD(x, y, z, FA[0], FA[1], FB[0], FB[1], FR), k = .22, h = Math.max(k - Math.abs(a - b), 0) / k; return Math.min(a, b) - h * h * k * .25; };
const nSurf = (x, y) => { const dx = x - SX, dy = Math.max(0, y - ST); return Math.sqrt(Math.max(.02, SR * SR - dx * dx - dy * dy)); };

let sharedH, sharedN;
// The same ㅎ and ㄴ as the promo film. Pose fields: x y z s yaw pitch roll sq lean open lx ly hats.
export class Char {
  constructor(kind) {
    this.kind = kind; this.mid = kind === 'H' ? 2.4 : 1.7;
    if (kind === 'H') {
      this.body = sharedH ||= hBody(); this.eyes = [new Eye(EYES.hR, 437.6, 964, hSurf), new Eye(EYES.hL, 437.6, 964, hSurf)];
      this.hats = [new Hat([-1.156, 4.96], [1.514, 4.92], .25, .23, .46, .48, .03, 1.3), new Hat([-.656, 6.06], [1.034, 6.10], .21, .19, .46, .44, .04, 4.1)];
    } else {
      sharedN ||= nets(nD, [-2.4, -.2, -1.4], [54, 61, 31], .0945);
      this.rest = sharedN.pos; this.body = { pos: sharedN.pos.slice(), nrm: sharedN.nrm.slice(), idx: sharedN.idx, version: 0 };
      this.eyes = [new Eye(EYES.nR, 890, 954, nSurf), new Eye(EYES.nL, 890, 954, nSurf)];
    }
  }
  draw(list, base, p, look) {
    const s = p.s ?? 1, sq = p.sq ?? 1, sx = 1 + (1 - sq) * (this.kind === 'H' ? .7 : .55), lean = p.lean || 0, open = Math.max(.1, p.open ?? 1), ly = p.ly || 0, H = this.kind === 'H';
    // ㅎ's eyes already sit to the right, so it glances left freely but only a little further right.
    const lx = H ? clamp((p.lx || 0) * 1.7 - .16, -1.1, .02) : clamp(p.lx || 0, -.25, .25), yaw = H ? Math.min(p.yaw || 0, .1) : p.yaw || 0;
    const inner = base.clone().t(p.x || 0, p.y || 0, p.z || 0).s(s).t(0, this.mid).rz(p.roll || 0).t(0, -this.mid).ry(yaw).rx(p.pitch || 0);
    const body = inner.clone(); if (H) body.rz(-lean); body.s(sx, sq, sx);
    const f = !H && Math.abs(lean) > 1e-3 ? (q) => {
      const HH = ST - SB, h = q.y > SB ? (q.y - SB) / HH : 0; if (h <= 0) return;
      const hh = Math.min(h, 1), a = lean * hh, cx = SX + HH * (1 - Math.cos(a)) / lean, cy = SB + HH * Math.sin(a) / lean, ex = (h - hh) * HH, dx = q.x - SX;
      q.x = cx + dx * Math.cos(a) + ex * Math.sin(a); q.y = cy - dx * Math.sin(a) + ex * Math.cos(a);
    } : null;
    const key = `${open.toFixed(3)},${lx.toFixed(3)},${ly.toFixed(3)},${H ? 0 : lean.toFixed(3)}`;
    if (key !== this.key) { this.key = key; for (const e of this.eyes) e.update(open, lx, ly, f); }
    const bk = H ? '' : lean.toFixed(3);
    if (bk !== this.bk) {
      this.bk = bk;
      if (!H) { const P = this.body.pos, S = this.rest, q = { x: 0, y: 0, z: 0 }; for (let i = 0; i < S.length; i += 3) { q.x = S[i]; q.y = S[i + 1]; if (f) f(q); P[i] = q.x; P[i + 1] = q.y; } computeNormals(this.body); this.body.version++; }
    }
    list.push({ mesh: this.body, m: body, mat: look.body });
    for (const e of this.eyes) list.push({ mesh: e.mesh, m: body, mat: look.eye, shadow: false });
    if (H) {
      const top = 2 * R, tx = Math.sin(lean) * top * sq, ty = Math.cos(lean) * top * sq - top;
      this.hats.forEach((h, k) => { const d = (p.hats && p.hats[k]) || {}; h.build(d.bend || 0); list.push({ mesh: h.mesh, m: inner.clone().t(h.piv[0] + tx * (k ? 1.18 : 1.06) + (d.dx || 0), h.piv[1] + ty * (k ? 1.06 : 1) + (d.dy || 0)).rz(-lean * .85 + (d.rot || 0)), mat: look.body }); });
    }
  }
}

// Springs that make the hats lag and the body squash. Feed it the root's acceleration.
export class Wobble {
  constructor(seed = 0) { this.a = new Float64Array(8); this.sq = 0; this.sqv = 0; this.lean = 0; this.leanv = 0; this.t = seed * 3.1; this.blink = 1.2 + seed; this.lx = this.ly = 0; }
  kick(v) { this.sqv -= v; }
  step(dt, ax = 0, ay = 0) {
    this.t += dt; const a = this.a, n = Math.max(1, Math.ceil(dt * 240)), h = dt / n, c = (v) => clamp(v, -200, 200); ax = c(ax); ay = c(ay);
    for (let i = 0; i < n; i++) {
      this.sqv += (-this.sq * 260 - this.sqv * 13) * h; this.sq += this.sqv * h;
      this.leanv += (-this.lean * 120 - this.leanv * 9 + ax * .5) * h; this.lean += this.leanv * h;
      const f = (j, k, d, F) => { a[j + 1] += (-k * a[j] - d * a[j + 1] + F) * h; a[j] += a[j + 1] * h; }, aq = c(this.sq * -260 - this.sqv * 13);
      f(0, 300, 13, -ay * .16 - aq * .16); f(2, 190, 9, -ay * .24 - aq * .26); f(4, 240, 11, ax * .05); f(6, 160, 8, ax * .08);
    }
  }
  pose(look = [0, 0], dt = .016) {
    const lim = (v, m) => m * Math.tanh(v / m), a = this.a, k = 1 - Math.exp(-dt * 10); this.lx += (look[0] - this.lx) * k; this.ly += (look[1] - this.ly) * k;
    if (this.t > this.blink + .2) this.blink = this.t + 1.6 + (Math.sin(this.t * 91.7) * .5 + .5) * 3.4;
    const d1 = Math.max(lim(a[0], .34), -.1), d2 = Math.max(lim(a[2], .62), d1 - .1), r1 = lim(a[4], .18), r2 = lim(a[6], .3);
    return { sq: 1 + lim(this.sq, .42) + .012 * Math.sin(this.t * 3.4), lean: lim(this.lean, .3), open: 1 - .93 * bump(this.t, this.blink, this.blink + .17), lx: this.lx, ly: this.ly, hats: [{ dy: d1, rot: r1, dx: -r1 * .5, bend: d1 * -.25 }, { dy: d2, rot: r2, dx: -r2 * .8, bend: d2 * -.25 }] };
  }
}
