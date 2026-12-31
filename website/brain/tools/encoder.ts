// 한녕 인코더(KcELECTRA-small, 12층 · 256차원 · 머리 4개)의 순전파. AssemblyScript + WASM SIMD.
// 빌드: npx asc encoder.ts -o ../model/encoder.wasm --enable simd --runtime stub -O3 --noAssert
//       npx asc encoder.ts -o ../model/encoder-fma.wasm --enable simd --enable relaxed-simd --runtime stub -O3 --noAssert
// 메모리 배치는 호출하는 쪽(encoder.worker.js)이 정합니다. 여기서는 받은 주소만 씁니다.

const H: i32 = 256, HEADS: i32 = 4, D: i32 = 64, FF: i32 = 1024;

// @ts-ignore: decorator
@inline function madd(a: v128, b: v128, c: v128): v128 {
  if (ASC_FEATURE_RELAXED_SIMD) return f32x4.relaxed_madd(a, b, c); // 곱하고 더하기를 한 번에
  return f32x4.add(c, f32x4.mul(a, b));
}

export function reserve(bytes: i32): void {
  const need = (bytes + 65535) >>> 16, have = memory.size();
  if (need > have) memory.grow(need - have);
}

// 가중치 W[out][in]을 출력 8개씩 묶어 [묶음][in][8]로 다시 놓습니다.
export function pack(src: usize, dst: usize, out: i32, inn: i32): void {
  for (let p = 0; p < out; p += 8)
    for (let i = 0; i < inn; i++)
      for (let k = 0; k < 8; k++) {
        store<f32>(dst, load<f32>(src + (((p + k) * inn + i) << 2)));
        dst += 4;
      }
}

// Y[rows][out] = X[rows][inn] · Wᵀ + b
export function linear(x: usize, w: usize, b: usize, y: usize, rows: i32, inn: i32, out: i32): void {
  const xs: usize = inn << 2, ys: usize = out << 2;
  let r = 0;
  for (; r + 4 <= rows; r += 4) {
    const x0 = x + <usize>r * xs, x1 = x0 + xs, x2 = x1 + xs, x3 = x2 + xs;
    let yp = y + <usize>r * ys, bp = b, wp = w;
    for (let p = 0; p < out; p += 8) {
      let a0 = v128.load(bp), a1 = v128.load(bp, 16);
      let b0 = a0, b1 = a1, c0 = a0, c1 = a1, d0 = a0, d1 = a1;
      for (let i: usize = 0; i < xs; i += 4) {
        const w0 = v128.load(wp), w1 = v128.load(wp, 16);
        wp += 32;
        let s = v128.load32_splat(x0 + i);
        a0 = madd(s, w0, a0); a1 = madd(s, w1, a1);
        s = v128.load32_splat(x1 + i);
        b0 = madd(s, w0, b0); b1 = madd(s, w1, b1);
        s = v128.load32_splat(x2 + i);
        c0 = madd(s, w0, c0); c1 = madd(s, w1, c1);
        s = v128.load32_splat(x3 + i);
        d0 = madd(s, w0, d0); d1 = madd(s, w1, d1);
      }
      v128.store(yp, a0); v128.store(yp, a1, 16);
      v128.store(yp + ys, b0); v128.store(yp + ys, b1, 16);
      v128.store(yp + 2 * ys, c0); v128.store(yp + 2 * ys, c1, 16);
      v128.store(yp + 3 * ys, d0); v128.store(yp + 3 * ys, d1, 16);
      yp += 32; bp += 32;
    }
  }
  for (; r < rows; r++) {
    const x0 = x + <usize>r * xs;
    let yp = y + <usize>r * ys, bp = b, wp = w;
    for (let p = 0; p < out; p += 8) {
      let a0 = v128.load(bp), a1 = v128.load(bp, 16);
      for (let i: usize = 0; i < xs; i += 4) {
        const s = v128.load32_splat(x0 + i);
        a0 = madd(s, v128.load(wp), a0); a1 = madd(s, v128.load(wp, 16), a1);
        wp += 32;
      }
      v128.store(yp, a0); v128.store(yp, a1, 16);
      yp += 32; bp += 32;
    }
  }
}

// @ts-ignore: decorator
@inline function exp4(x: v128): v128 {
  x = f32x4.max(f32x4.min(x, f32x4.splat(88.0)), f32x4.splat(-87.0));
  const n = f32x4.nearest(f32x4.mul(x, f32x4.splat(1.44269504088896341)));
  let r = f32x4.sub(x, f32x4.mul(n, f32x4.splat(0.693359375)));
  r = f32x4.sub(r, f32x4.mul(n, f32x4.splat(-2.12194440e-4)));
  let p = f32x4.splat(1.9875691500e-4);
  p = f32x4.add(f32x4.mul(p, r), f32x4.splat(1.3981999507e-3));
  p = f32x4.add(f32x4.mul(p, r), f32x4.splat(8.3334519073e-3));
  p = f32x4.add(f32x4.mul(p, r), f32x4.splat(4.1665795894e-2));
  p = f32x4.add(f32x4.mul(p, r), f32x4.splat(1.6666665459e-1));
  p = f32x4.add(f32x4.mul(p, r), f32x4.splat(5.0000001201e-1));
  p = f32x4.add(f32x4.mul(f32x4.mul(p, r), r), f32x4.add(r, f32x4.splat(1.0)));
  const e = i32x4.shl(i32x4.add(i32x4.trunc_sat_f32x4_s(n), i32x4.splat(127)), 23);
  return f32x4.mul(p, e);
}

// 정확한 GELU: x · Φ(x). erf는 Abramowitz–Stegun 7.1.26 (오차 1.5e-7 이하).
export function gelu(x: usize, n: i32): void {
  const one = f32x4.splat(1), sign = i32x4.splat(0x80000000);
  for (let i = 0; i < n; i += 4, x += 16) {
    const v = v128.load(x), z = f32x4.mul(f32x4.abs(v), f32x4.splat(0.70710678118654752));
    const t = f32x4.div(one, f32x4.add(one, f32x4.mul(z, f32x4.splat(0.3275911))));
    let p = f32x4.splat(1.061405429);
    p = f32x4.add(f32x4.mul(p, t), f32x4.splat(-1.453152027));
    p = f32x4.add(f32x4.mul(p, t), f32x4.splat(1.421413741));
    p = f32x4.add(f32x4.mul(p, t), f32x4.splat(-0.284496736));
    p = f32x4.add(f32x4.mul(p, t), f32x4.splat(0.254829592));
    const erf = f32x4.sub(one, f32x4.mul(f32x4.mul(p, t), exp4(f32x4.neg(f32x4.mul(z, z)))));
    const s = v128.or(erf, v128.and(v, sign));
    v128.store(x, f32x4.mul(f32x4.mul(v, f32x4.splat(0.5)), f32x4.add(one, s)));
  }
}

// @ts-ignore: decorator
@inline function sum4(v: v128): f32 {
  return f32x4.extract_lane(v, 0) + f32x4.extract_lane(v, 1) + f32x4.extract_lane(v, 2) + f32x4.extract_lane(v, 3);
}

export function norm(x: usize, g: usize, b: usize, rows: i32, n: i32): void {
  const bytes: usize = n << 2;
  for (let r = 0; r < rows; r++, x += bytes) {
    let s = f32x4.splat(0);
    for (let i: usize = 0; i < bytes; i += 16) s = f32x4.add(s, v128.load(x + i));
    const m = f32x4.splat(sum4(s) / <f32>n);
    s = f32x4.splat(0);
    for (let i: usize = 0; i < bytes; i += 16) { const d = f32x4.sub(v128.load(x + i), m); s = madd(d, d, s); }
    const k = f32x4.splat(1.0 / sqrt<f32>(sum4(s) / <f32>n + 5.9604645e-8));
    for (let i: usize = 0; i < bytes; i += 16)
      v128.store(x + i, f32x4.add(f32x4.mul(f32x4.mul(f32x4.sub(v128.load(x + i), m), k), v128.load(g + i)), v128.load(b + i)));
  }
}

// @ts-ignore: decorator
@inline function add(x: usize, y: usize, n: i32): void {
  for (let i: usize = 0; i < <usize>(n << 2); i += 16) v128.store(x + i, f32x4.add(v128.load(x + i), v128.load(y + i)));
}

// 한 층. x[T][256]을 제자리에서 바꾸고, att[T][T]에 머리 4개의 평균 attention을 남깁니다.
// w: q.w q.b k.w k.b v.w v.b o.w o.b ln1.g ln1.b f1.w f1.b f2.w f2.b ln2.g ln2.b 의 주소 16개.
export function layer(x: usize, w: usize, T: i32, att: usize, tmp: usize): void {
  const q = tmp, k = q + (T * H << 2), v = k + (T * H << 2), o = v + (T * H << 2), a = o + (T * H << 2), f = a + ((T + 4) * 4);
  linear(x, load<u32>(w), load<u32>(w, 4), q, T, H, H);
  linear(x, load<u32>(w, 8), load<u32>(w, 12), k, T, H, H);
  linear(x, load<u32>(w, 16), load<u32>(w, 20), v, T, H, H);
  memory.fill(att, 0, T * T << 2);
  memory.fill(o, 0, T * H << 2);
  for (let h = 0; h < HEADS; h++) {
    const off: usize = h * D << 2;
    for (let i = 0; i < T; i++) {
      const qi = q + (i * H << 2) + off, oi = o + (i * H << 2) + off;
      let top: f32 = -Infinity;
      for (let j = 0; j < T; j++) {
        const kj = k + (j * H << 2) + off;
        let s = f32x4.splat(0), s2 = f32x4.splat(0);
        for (let d: usize = 0; d < 256; d += 32) {
          s = madd(v128.load(qi + d), v128.load(kj + d), s);
          s2 = madd(v128.load(qi + d, 16), v128.load(kj + d, 16), s2);
        }
        const e: f32 = sum4(f32x4.add(s, s2)) * 0.125;
        store<f32>(a + (j << 2), e);
        if (e > top) top = e;
      }
      let total: f32 = 0;
      const t4 = f32x4.splat(top);
      for (let j = 0; j < T; j += 4) v128.store(a + (j << 2), exp4(f32x4.sub(v128.load(a + (j << 2)), t4)));
      for (let j = 0; j < T; j++) total += load<f32>(a + (j << 2));
      for (let j = 0; j < T; j++) {
        const p: f32 = load<f32>(a + (j << 2)) / total, s = f32x4.splat(p), vj = v + (j * H << 2) + off;
        const ap = att + ((i * T + j) << 2);
        store<f32>(ap, load<f32>(ap) + p * 0.25);
        for (let d: usize = 0; d < 256; d += 16) v128.store(oi + d, madd(s, v128.load(vj + d), v128.load(oi + d)));
      }
    }
  }
  linear(o, load<u32>(w, 24), load<u32>(w, 28), q, T, H, H);
  add(x, q, T * H);
  norm(x, load<u32>(w, 32), load<u32>(w, 36), T, H);
  linear(x, load<u32>(w, 40), load<u32>(w, 44), f, T, H, FF);
  gelu(f, T * FF);
  linear(f, load<u32>(w, 48), load<u32>(w, 52), q, T, FF, H);
  add(x, q, T * H);
  norm(x, load<u32>(w, 56), load<u32>(w, 60), T, H);
}
