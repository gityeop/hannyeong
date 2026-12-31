// 화면 밝기의 기준(scale.bin)과, 모델을 받는 동안 보여 줄 미리 계산한 실제 값(demo.bin.gz)을 만듭니다.
//   node make-data.mjs
import fs from 'node:fs'; import zlib from 'node:zlib';
import { Brain } from '../js/brain.js'; import { Encoder, LAYERS, WIDTH } from '../js/encoder.js'; import { pack } from '../js/pack.js'; import { keysFor } from '../js/hangul.js';
const M = new URL('../model/', import.meta.url), file = (n) => new URL(n, M);
const gun = (n) => { const b = zlib.gunzipSync(fs.readFileSync(file(n))); return b.buffer.slice(b.byteOffset, b.byteOffset + b.length); };
const weights = gun('weights.bin.gz'), encoder = await Encoder.load(fs.readFileSync(file('encoder-fma.wasm')), weights), seen = [];
let watch = true;
const brain = new Brain(JSON.parse(Buffer.from(gun('tables.json.gz')).toString()), weights, async (rows) => rows.map((r) => { const o = encoder.run(r); if (watch) seen.push(o); return o; }));
for (const s of ['안녕 hello', '오늘 meeting 몇 시야', '이 code 한번 review 해줘', 'good morning everyone', '버스가 늦게 와서 미안해', 'button 색을 바꿔봤어', '새로운 idea 있으면 말해줘']) {
  let before = ''; for (const w of s.split(' ')) { const raw = keysFor(w); for (let n = 1; n <= raw.length; n++) await brain.read(raw.slice(0, n), before, false); before += w + ' '; }
}
const N = LAYERS * WIDTH, scale = new Float32Array(2 * N + LAYERS);
for (const o of seen) for (let i = 0; i < N; i++) scale[i] += o.layers[i] / seen.length;
for (const o of seen) for (let i = 0; i < N; i++) scale[N + i] += (o.layers[i] - scale[i]) ** 2 / seen.length;
for (let i = 0; i < N; i++) scale[N + i] = Math.max(Math.sqrt(scale[N + i]), 1e-4);
for (const o of seen) for (let l = 0; l < LAYERS; l++) for (let t = 0; t < o.T; t++) scale[2 * N + l] += o.norms[l * o.T + t] / o.T / seen.length;
fs.writeFileSync(file('scale.bin'), scale); watch = false;

const steps = [], parts = []; let before = '', at = 0;
for (const w of ['안녕', 'hello']) {
  const raw = keysFor(w);
  for (let n = 1; n <= raw.length + 1; n++) {
    const end = n > raw.length, r = pack(await brain.read(raw.slice(0, n), before, end), scale), bin = {};
    for (const k of ['z', 'e', 'n', 'h', 'p']) { bin[k] = [at, r[k].length]; parts.push(r[k]); at += r[k].length; }
    delete r.ms; steps.push({ key: end ? ' ' : raw[n - 1], ...r, ...bin });
    if (end) { console.log(raw, '→', r.text); before += r.text + ' '; }
  }
}
const head = Buffer.from(JSON.stringify(steps)), size = Buffer.alloc(4); size.writeUInt32LE(head.length);
fs.writeFileSync(file('demo.bin.gz'), zlib.gzipSync(Buffer.concat([size, head, ...parts.map((p) => Buffer.from(p))]), { level: 9 }));
console.log('scale', seen.length, 'demo', fs.statSync(file('demo.bin.gz')).size);
