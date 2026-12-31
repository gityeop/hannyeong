// 화면 밝기의 기준(scale.bin)과, 모델을 받는 동안 예시 문장을 누르면 보여 줄 미리 계산한 실제 값(sample-N.bin.gz)을 만듭니다.
//   node make-data.mjs scale
//   node make-data.mjs samples
import fs from 'node:fs'; import zlib from 'node:zlib';
import { Brain } from '../js/brain.js'; import { Encoder, LAYERS, WIDTH } from '../js/encoder.js'; import { pack } from '../js/pack.js'; import { keysFor } from '../js/hangul.js';
const M = new URL('../model/', import.meta.url), file = (n) => new URL(n, M);
const gun = (n) => { const b = zlib.gunzipSync(fs.readFileSync(file(n))); return b.buffer.slice(b.byteOffset, b.byteOffset + b.length); };
const weights = gun('weights.bin.gz'), encoder = await Encoder.load(fs.readFileSync(file('encoder-fma.wasm')), weights), seen = [];
let watch = true;
const brain = new Brain(JSON.parse(Buffer.from(gun('tables.json.gz')).toString()), weights, async (rows) => rows.map((r) => { const o = encoder.run(r); if (watch) seen.push(o); return o; }));
const N = LAYERS * WIDTH;
if (process.argv[2] === 'scale') {
for (const s of ['안녕 hello', '오늘 meeting 몇 시야', '이 code 한번 review 해줘', 'good morning everyone', '버스가 늦게 와서 미안해', 'button 색을 바꿔봤어', '새로운 idea 있으면 말해줘']) {
  let before = ''; for (const w of s.split(' ')) { const raw = keysFor(w); for (let n = 1; n <= raw.length; n++) await brain.read(raw.slice(0, n), before, false); before += w + ' '; }
}
const scale = new Float32Array(2 * N + LAYERS);
for (const o of seen) for (let i = 0; i < N; i++) scale[i] += o.layers[i] / seen.length;
for (const o of seen) for (let i = 0; i < N; i++) scale[N + i] += (o.layers[i] - scale[i]) ** 2 / seen.length;
for (let i = 0; i < N; i++) scale[N + i] = Math.max(Math.sqrt(scale[N + i]), 1e-4);
for (const o of seen) for (let l = 0; l < LAYERS; l++) for (let t = 0; t < o.T; t++) scale[2 * N + l] += o.norms[l * o.T + t] / o.T / seen.length;
fs.writeFileSync(file('scale.bin'), scale); console.log('scale', seen.length);
}

if (process.argv[2] === 'samples') {
  watch = false; const b = fs.readFileSync(file('scale.bin')), scale = new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.length)), list = fs.readFileSync(new URL('../js/main.js', import.meta.url), 'utf8').match(/const SAMPLES = \[(.*?)\];/s)[1].match(/'[^']+'/g).map((s) => s.slice(1, -1));
  for (const [i, sentence] of list.entries()) {
    const steps = [], parts = []; let before = '', at = 0;
    for (const part of sentence.split(' ')) {
      const [, w, mark] = part.match(/^(.*?)([?.!,]?)$/), raw = keysFor(w), sep = mark + ' ';
      for (let n = 1; n <= raw.length + 1; n++) {
        const end = n > raw.length, r = pack(await brain.read(raw.slice(0, n), before, end), scale), bin = {};
        // 화면 밝기에만 쓰는 값이라 16칸 단위로 반올림해 크기를 줄입니다.
        for (const k of ['z', 'n', 'h', 'p']) for (let j = 0; j < r[k].length; j++) r[k][j] = Math.min(255, Math.round(r[k][j] / 16) * 16);
        for (const k of ['z', 'e', 'n', 'h', 'p']) { bin[k] = [at, r[k].length]; parts.push(Buffer.from(r[k])); at += r[k].length; }
        delete r.ms; delete r.tokens; steps.push({ key: end ? ' ' : raw[n - 1], ...(end && { sep }), ...r, ...bin }); if (end) { if (r.text !== w) throw new Error(`${w} → ${r.text}`); before += r.text + sep; }
      }
    }
    const head = Buffer.from(JSON.stringify(steps)), size = Buffer.alloc(4); size.writeUInt32LE(head.length); const out = zlib.gzipSync(Buffer.concat([size, head, ...parts]), { level: 9 });
    fs.writeFileSync(file(`sample-${i + 1}.bin.gz`), out); console.log(sentence, steps.length, out.length);
  }
}
