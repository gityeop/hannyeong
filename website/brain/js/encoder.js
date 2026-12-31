// 후보 하나를 12층에 통과시키고 층마다 실제 값을 남깁니다.
import { Weights } from './weights.js?v=20270101';
const KEYS = ['attention_self_query', 'attention_self_key', 'attention_self_value', 'attention_output_dense', 'attention_output_LayerNorm', 'intermediate_dense', 'output_dense', 'output_LayerNorm'];
export const LAYERS = 12, WIDTH = 256, EDGES = 24;

export class Encoder {
  static async load(wasm, buffer) {
    const { instance } = await WebAssembly.instantiate(wasm, { env: { abort() { throw new Error('encoder'); } } });
    return new Encoder(instance.exports, new Weights(buffer));
  }
  constructor(wasm, weights) {
    this.wasm = wasm; this.top = 65536; const M = this.max = 160;
    const names = ['ln.g', 'ln.b', 'project.w', 'project.b', ...Array.from({ length: LAYERS }, (_, l) => KEYS.flatMap((k) => [`${l}.${k}.weight`, `${l}.${k}.bias`])).flat()];
    const sizes = names.map((n) => weights.shape(n).reduce((a, b) => a * b)), total = sizes.reduce((a, b) => a + b) * 4;
    wasm.reserve(65536 + total + 4 * 1024 * 1024 + 64 * names.length + M * 4096 + M * 5 * 1024 + M * M * 4 + 65536);
    const take = (bytes) => { const at = this.top; this.top += bytes + 63 & ~63; return at; }, scratch = 65536 + total + 64 * names.length + 65536 & ~63;
    const at = {};
    names.forEach((name, i) => {
      const shape = weights.shape(name), here = at[name] = take(sizes[i] * 4);
      if (shape.length === 1) weights.read(name, new Float32Array(wasm.memory.buffer, here, sizes[i]));
      else { weights.read(name, new Float32Array(wasm.memory.buffer, scratch, sizes[i])); wasm.pack(scratch, here, shape[0], shape[1]); }
    });
    this.at = at; this.top = scratch;
    this.table = take(LAYERS * 64);
    const table = new Uint32Array(wasm.memory.buffer, this.table, LAYERS * 16);
    for (let l = 0; l < LAYERS; l++) KEYS.forEach((k, i) => { table[l * 16 + i * 2] = at[`${l}.${k}.weight`]; table[l * 16 + i * 2 + 1] = at[`${l}.${k}.bias`]; });
    this.x0 = take(M * 512); this.x = take(M * 1024); this.att = take(M * M * 4); this.tmp = take(M * 4096 + M * 4096 + 65536);
    wasm.reserve(this.top);
  }
  // embedded: 토큰 T개 × 128
  run(embedded) {
    const { wasm, at } = this, T = embedded.length / 128, F = (p, n) => new Float32Array(wasm.memory.buffer, p, n);
    if (T > this.max) throw new Error('too long');
    F(this.x0, T * 128).set(embedded);
    wasm.norm(this.x0, at['ln.g'], at['ln.b'], T, 128);
    wasm.linear(this.x0, at['project.w'], at['project.b'], this.x, T, 128, 256);
    const layers = new Float32Array(LAYERS * WIDTH), norms = new Float32Array(LAYERS * T), edges = new Float32Array(LAYERS * EDGES * 3), x = F(this.x, T * 256), att = F(this.att, T * T);
    const last = new Float32Array(T * 256); last.set(x);
    for (let l = 0; l < LAYERS; l++) {
      wasm.layer(this.x, this.table + l * 64, T, this.att, this.tmp);
      const mean = layers.subarray(l * WIDTH, (l + 1) * WIDTH);
      for (let t = 0, i = 0; t < T; t++) { let moved = 0; for (let k = 0; k < WIDTH; k++, i++) { mean[k] += x[i]; const d = x[i] - last[i]; moved += d * d; last[i] = x[i]; } norms[l * T + t] = Math.sqrt(moved / WIDTH); }
      for (let k = 0; k < WIDTH; k++) mean[k] /= T;
      // 자기 자신을 보는 것 말고 가장 강한 연결만 화면용으로 고릅니다.
      const order = []; for (let i = 0; i < T * T; i++) if (i % T !== (i / T | 0)) order.push(i);
      order.sort((a, b) => att[b] - att[a]);
      for (let k = 0; k < EDGES && k < order.length; k++) edges.set([order[k] % T, order[k] / T | 0, att[order[k]]], (l * EDGES + k) * 3);
    }
    return { layers, norms, edges, T };
  }
}
