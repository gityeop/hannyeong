export const TAU = Math.PI * 2;
export const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
export const lerp = (a, b, u) => a + (b - a) * u;
export const smooth = (u) => { u = clamp(u); return u * u * (3 - 2 * u); };
export const bump = (t, a, b) => (t <= a || t >= b ? 0 : Math.sin(Math.PI * (t - a) / (b - a)));

// Column-major 4x4 matrix with chained transforms: new Mat().t(x, y, z).ry(a).s(2)
export class Mat {
  constructor(e) { this.e = e || new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]); }
  clone() { return new Mat(this.e.slice()); }
  mul(b) {
    const a = this.e, q = b.e || b, o = new Float32Array(16);
    for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) o[c * 4 + r] = a[r] * q[c * 4] + a[4 + r] * q[c * 4 + 1] + a[8 + r] * q[c * 4 + 2] + a[12 + r] * q[c * 4 + 3];
    this.e = o; return this;
  }
  t(x, y, z = 0) { return this.mul([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]); }
  s(x, y = x, z = x) { return this.mul([x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1]); }
  rx(a) { const c = Math.cos(a), s = Math.sin(a); return this.mul([1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1]); }
  ry(a) { const c = Math.cos(a), s = Math.sin(a); return this.mul([c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1]); }
  rz(a) { const c = Math.cos(a), s = Math.sin(a); return this.mul([c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]); }
  // Inverse transpose of the upper 3x3, for normals.
  normal() {
    const [a, b, c, , d, e, f, , g, h, i] = this.e;
    const A = e * i - f * h, B = f * g - d * i, C = d * h - e * g, k = 1 / (a * A + b * B + c * C);
    return new Float32Array([A * k, B * k, C * k, (c * h - b * i) * k, (a * i - c * g) * k, (b * g - a * h) * k, (b * f - c * e) * k, (c * d - a * f) * k, (a * e - b * d) * k]);
  }
}
export function lookAt(eye, at, up = [0, 1, 0]) {
  const n = (v) => { const l = Math.hypot(...v) || 1; return v.map((x) => x / l); }, x = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]], d = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  const f = n(eye.map((v, i) => v - at[i])), r = n(x(up, f)), u = x(f, r);
  return new Mat(new Float32Array([r[0], u[0], f[0], 0, r[1], u[1], f[1], 0, r[2], u[2], f[2], 0, -d(r, eye), -d(u, eye), -d(f, eye), 1]));
}
export function perspective(fov, aspect, near, far) {
  const f = 1 / Math.tan(fov / 2);
  return new Mat(new Float32Array([f / aspect, 0, 0, 0, 0, f, 0, 0, 0, 0, (far + near) / (near - far), -1, 0, 0, 2 * far * near / (near - far), 0]));
}
export function ortho(s, near, far) {
  return new Mat(new Float32Array([1 / s, 0, 0, 0, 0, 1 / s, 0, 0, 0, 0, -2 / (far - near), 0, 0, 0, -(far + near) / (far - near), 1]));
}

// Damped spring: call step(dt) every frame, read .x.
export class Spring {
  constructor(x = 0, k = 120, c = 14) { this.x = this.to = x; this.v = 0; this.k = k; this.c = c; }
  step(dt) { const n = Math.max(1, Math.ceil(dt * 240)), h = dt / n; for (let i = 0; i < n; i++) { this.v += ((this.to - this.x) * this.k - this.v * this.c) * h; this.x += this.v * h; } return this.x; }
}
