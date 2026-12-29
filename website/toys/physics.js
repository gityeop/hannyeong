// 2D rigid bodies made of circles: enough for keycaps to pile up and for two round characters to stand among them.
import { clamp } from './math.js';

const G = -36, H = 1 / 120;

export function capCircles(w, h) { // rounded rectangle outline
  const r = Math.min(w, h) * .21, x = w / 2 - r, y = h / 2 - r, out = [], nx = Math.max(1, Math.round(2 * x / (r * 1.0))), ny = Math.max(1, Math.round(2 * y / (r * 1.0)));
  for (let i = 0; i <= nx; i++) { const u = -x + 2 * x * i / nx; out.push([u, y, r], [u, -y, r]); }
  for (let i = 1; i < ny; i++) { const v = -y + 2 * y * i / ny; out.push([x, v, r], [-x, v, r]); }
  const m = Math.min(w, h) / 2 * .97, span = Math.max(0, w / 2 - m), k = span ? 2 : 0; // solid middle, so nothing slips inside a wide key
  for (let i = 0; i <= k; i++) out.push([k ? -span + 2 * span * i / k : 0, 0, m]);
  return out;
}

export class Body {
  constructor(circles, mass, inertia, x, y, o = {}) {
    this.c = circles; this.im = 1 / mass; this.ii = 1 / inertia; this.x = x; this.y = y; this.a = 0; this.vx = this.vy = this.w = 0; this.ax = this.ay = 0; this.age = 0; this.hit = 0; this.touch = false;
    this.R = Math.max(...circles.map(([cx, cy, r]) => Math.hypot(cx, cy) + r)); this.w0 = circles.map(() => [0, 0]); Object.assign(this, o);
  }
  place() { const c = Math.cos(this.a), s = Math.sin(this.a); this.c.forEach(([x, y], i) => { this.w0[i][0] = x * c - y * s; this.w0[i][1] = x * s + y * c; }); }
  push(ix, iy, rx = 0, ry = 0) { this.vx += ix * this.im; this.vy += iy * this.im; this.w += (rx * iy - ry * ix) * this.ii; }
}

export class World {
  constructor(half) { this.half = half; this.bodies = []; this.acc = 0; this.grab = null; }
  step(dt) { this.acc = Math.min(this.acc + dt, .05); while (this.acc >= H) { this.acc -= H; this.tick(); } }
  tick() {
    const B = this.bodies, C = [];
    for (const b of B) {
      const vx = b.vx, vy = b.vy; b.vy += G * H; b.age += H;
      if (b.upright) { b.w += (-Math.sin(b.a) * b.upright - b.w * 7) * H; b.vx += clamp((b.home - b.x) * 3 - b.vx * (b.touch ? 2.4 : .2), -14, 14) * H; }
      else b.w += -Math.sin(b.a) * (b.touch ? 14 : 60) * H - b.w * (b.touch ? 1 : 5) * H; // keycaps like to land with the legend up
      b.vx *= .9995; b.w *= .996; b.ovx = vx; b.ovy = vy; b.touch = false;
    }
    if (this.grab) { const { b, lx, ly, x, y } = this.grab, c = Math.cos(b.a), s = Math.sin(b.a), rx = lx * c - ly * s, ry = lx * s + ly * c, m = 1 / b.im; const px = b.x + rx, py = b.y + ry, vx = b.vx - b.w * ry, vy = b.vy + b.w * rx; b.push(clamp((x - px) * 260 - vx * 26, -900, 900) * m * H, (clamp((y - py) * 260 - vy * 26, -900, 900) - G) * m * H, rx * .35, ry * .35); }
    for (const b of B) b.place();
    const wall = this.half;
    for (let i = 0; i < B.length; i++) {
      const a = B[i];
      if (a.y - a.R < .05 || a.x - a.R < -wall || a.x + a.R > wall) a.c.forEach(([, , r], k) => {
        const [rx, ry] = a.w0[k];
        if (a.y + ry < r) C.push({ a, nx: 0, ny: 1, rax: rx, ray: ry - r, pen: r - a.y - ry });
        if (a.x + rx < r - wall) C.push({ a, nx: 1, ny: 0, rax: rx - r, ray: ry, pen: r - wall - a.x - rx });
        if (a.x + rx > wall - r) C.push({ a, nx: -1, ny: 0, rax: rx + r, ray: ry, pen: a.x + rx - wall + r });
      });
      for (let j = i + 1; j < B.length; j++) {
        const b = B[j]; if (Math.hypot(a.x - b.x, a.y - b.y) > a.R + b.R) continue;
        for (let k = 0; k < a.c.length; k++) for (let m = 0; m < b.c.length; m++) {
          const ax = a.x + a.w0[k][0], ay = a.y + a.w0[k][1], dx = ax - b.x - b.w0[m][0], dy = ay - b.y - b.w0[m][1], r = a.c[k][2] + b.c[m][2], q = dx * dx + dy * dy; if (q >= r * r || q < 1e-9) continue;
          const d = Math.sqrt(q), nx = dx / d, ny = dy / d; C.push({ a, b, nx, ny, rax: a.w0[k][0] - nx * a.c[k][2], ray: a.w0[k][1] - ny * a.c[k][2], rbx: b.w0[m][0] + nx * b.c[m][2], rby: b.w0[m][1] + ny * b.c[m][2], pen: r - d });
        }
      }
    }
    for (const c of C) {
      const { a, b, nx, ny } = c, ra = c.rax * ny - c.ray * nx, rb = b ? c.rbx * ny - c.rby * nx : 0, ta = c.rax * nx + c.ray * ny, tb = b ? c.rbx * nx + c.rby * ny : 0;
      c.mn = 1 / (a.im + ra * ra * a.ii + (b ? b.im + rb * rb * b.ii : 0)); c.mt = 1 / (a.im + ta * ta * a.ii + (b ? b.im + tb * tb * b.ii : 0)); c.jn = c.jt = 0;
      const vn = this.rel(c, nx, ny); c.bias = Math.min(6, Math.max(0, c.pen - .02) * 24) + (vn < -4 ? -vn * .22 : 0);
      a.touch = true; if (b) b.touch = true; if (vn < -5) { a.hit = Math.max(a.hit, -vn); if (b) b.hit = Math.max(b.hit, -vn); }
    }
    for (let k = 0; k < 10; k++) for (const c of C) {
      const { nx, ny } = c, j0 = c.jn; c.jn = Math.max(0, j0 + (c.bias - this.rel(c, nx, ny)) * c.mn); this.apply(c, nx * (c.jn - j0), ny * (c.jn - j0));
      const f0 = c.jt, max = .5 * c.jn; c.jt = clamp(f0 - this.rel(c, -ny, nx) * c.mt, -max, max); this.apply(c, -ny * (c.jt - f0), nx * (c.jt - f0));
    }
    for (const b of B) { b.x += b.vx * H; b.y += b.vy * H; b.a += b.w * H; b.ax = b.ax * .8 + (b.vx - b.ovx) / H * .2; b.ay = b.ay * .8 + (b.vy - b.ovy) / H * .2; }
  }
  rel(c, nx, ny) { const { a, b } = c; let v = (a.vx - a.w * c.ray) * nx + (a.vy + a.w * c.rax) * ny; if (b) v -= (b.vx - b.w * c.rby) * nx + (b.vy + b.w * c.rbx) * ny; return v; }
  apply(c, ix, iy) { c.a.push(ix, iy, c.rax, c.ray); if (c.b) c.b.push(-ix, -iy, c.rbx, c.rby); }
  at(x, y, reach = .2) { let best = null, bd = reach; for (const b of this.bodies) b.c.forEach(([, , r], k) => { const d = Math.hypot(x - b.x - b.w0[k][0], y - b.y - b.w0[k][1]) - r; if (d < bd) { bd = d; best = b; } }); if (!best) for (const b of this.bodies) if (b.box && Math.abs(x - b.x) < b.R * .7 && Math.abs(y - b.y) < b.R * .7) return b; return best; }
}
