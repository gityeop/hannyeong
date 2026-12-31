// 모델을 내려받아 준비하고, 글쇠를 차례로 읽습니다. 입력한 글은 이 워커를 떠나 어디로도 가지 않습니다.
import { Brain } from './brain.js?v=20270101';
import { pack, buffers } from './pack.js?v=20270101';

const MODEL = new URL('../model/', import.meta.url), VERSION = '?v=20270101';
let brain, scale, workers = [], waiting = new Map(), serial = 0, text = '', queue = [], busy = false;

async function download(name, onBytes, left = 2) {
  let got = 0;
  try {
    const response = await fetch(new URL(name + VERSION, MODEL));
    if (!response.ok) throw new Error(`${name} ${response.status}`);
    let stream = response.body.pipeThrough(new TransformStream({ transform(chunk, c) { got += chunk.length; onBytes(chunk.length); c.enqueue(chunk); } }));
    if (name.endsWith('.gz')) stream = stream.pipeThrough(new DecompressionStream('gzip'));
    return await new Response(stream).arrayBuffer();
  } catch (error) { // 연결이 끊기면 처음부터 두 번까지 다시 받습니다.
    if (!left) throw error;
    onBytes(-got); await new Promise((done) => setTimeout(done, 800));
    return download(name, onBytes, left - 1);
  }
}
const relaxed = () => WebAssembly.validate(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 15, 1, 13, 0, 65, 1, 253, 15, 65, 2, 253, 15, 253, 128, 2, 11]));

async function start({ sizes, count }) {
  const began = performance.now(), total = sizes.weights + sizes.tables; let got = 0;
  const step = (n) => { got += n; postMessage({ type: 'progress', value: Math.min(1, got / total) }); };
  const [weights, tables, wasm, stats] = await Promise.all([download('weights.bin.gz', step), download('tables.json.gz', step), download(relaxed() ? 'encoder-fma.wasm' : 'encoder.wasm', () => {}), download('scale.bin', () => {})]);
  scale = new Float32Array(stats);
  workers = await Promise.all(Array.from({ length: count }, () => new Promise((done, fail) => {
    const w = new Worker(new URL('./encoder.worker.js?v=20270101', import.meta.url), { type: 'module' });
    w.onerror = (e) => fail(new Error(e.message || 'encoder worker'));
    w.onmessage = ({ data }) => { if (data.ready) return done(w); waiting.get(data.id)(data.out); waiting.delete(data.id); };
    w.postMessage({ wasm, weights });
  })));
  brain = new Brain(JSON.parse(new TextDecoder().decode(tables)), weights, async (rows) => {
    // 후보는 서로 기다릴 필요가 없어 워커마다 나눠 맡습니다.
    const lanes = workers.map(() => []); rows.forEach((_, i) => lanes[i % lanes.length].push(i));
    const out = [];
    await Promise.all(lanes.map((lane, w) => lane.length && new Promise((done) => {
      const id = ++serial; waiting.set(id, (found) => { found.forEach((f, k) => { out[lane[k]] = f; }); done(); });
      workers[w].postMessage({ id, rows: lane.map((i) => rows[i]) });
    })));
    return out;
  });
  for (const raw of ['d', 'dkssud', 'dkssudgktpdy']) await brain.read(raw, '', false); // 데우기
  brain.last = null;
  postMessage({ type: 'ready', seconds: (performance.now() - began) / 1000, count });
  run();
}

async function run() {
  if (busy || !brain) return;
  busy = true;
  try {
    while (queue.length) {
      const job = queue.shift();
      if (job.op === 'reset') { text = job.text || ''; continue; }
      if (job.op === 'erase') { text = [...text].slice(0, -1).join(''); continue; }
      if (job.op === 'cut') { text = text.replace(job.composing ? /\S*$/ : /\S* *$/, ''); continue; } // 띄어쓰기 기준 낱말 하나
      if (job.op === 'add') { text += job.sep; continue; }
      // 계산이 밀리면 지나간 글쇠는 건너뛰고 가장 새 글쇠를 봅니다. 낱말이 끝날 때는 건너뛰지 않습니다.
      if (job.op !== 'commit' && queue.length) { postMessage({ type: 'skipped', id: job.id }); continue; }
      const before = job.before ?? text, r = await brain.read(job.raw, before, job.op === 'commit');
      if (job.op === 'commit') text += r.text + job.sep;
      const m = pack(r, scale);
      postMessage({ type: job.op, id: job.id, before, result: m }, buffers(m));
    }
  } catch (error) { postMessage({ type: 'failed', message: String(error?.message || error) }); }
  busy = false;
}
onmessage = ({ data }) => {
  if (data.op === 'start') start(data).catch((error) => postMessage({ type: 'failed', message: String(error?.message || error) }));
  else { if (data.op === 'reset') queue = []; queue.push(data); run(); }
};
