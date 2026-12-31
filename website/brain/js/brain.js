// 글쇠 줄 하나를 읽습니다: 후보 → 거르기 → 인코더 → 판정. 앱의 계산 순서 그대로입니다.
import { candidates } from './hangul.js?v=20270101';
import { Evidence, lexical } from './evidence.js?v=20270101';
import { Tokenizer } from './tokenizer.js?v=20270101';
import { Weights } from './weights.js?v=20270101';
import * as rules from './rules.js?v=20270101';

const CHAT = { rc: 4, de: 4, re: 6, cc: 3.5, cz: 4, rt: 4 }, OUT = -10000;
const gelu = (x) => { // 정확한 GELU
  const z = Math.abs(x) * Math.SQRT1_2, t = 1 / (1 + .3275911 * z);
  const e = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - .284496736) * t + .254829592) * t * Math.exp(-z * z);
  return .5 * x * (1 + (x < 0 ? -e : e));
};
function normed(x) {
  let m = 0, v = 0; for (const a of x) m += a; m /= x.length; for (const a of x) v += (a - m) ** 2;
  const k = 1 / Math.sqrt(v / x.length + 1e-5); return x.map((a) => (a - m) * k);
}
export function choose(scores, { margin, gap }) {
  const best = scores[1] > scores[0] ? 1 : 0;
  if (scores.length <= 2) return best;
  let index = 2; for (let i = 3; i < scores.length; i++) if (scores[i] > scores[index]) index = i;
  let runner = OUT; for (let i = 2; i < scores.length; i++) if (i !== index && scores[i] > runner) runner = scores[i];
  return scores[index] - scores[best] >= margin && scores[index] - runner >= gap ? index : best;
}

class Judge { // 입력 → 128 → 1
  constructor(weights, name) { [this.w0, this.b0, this.w1, this.b1] = ['0.weight', '0.bias', '2.weight', '2.bias'].map((k) => weights.read(`${name}.net.${k}`)); }
  run(x) {
    const n = x.length, hidden = new Float32Array(128); let score = this.b1[0];
    for (let o = 0; o < 128; o++) { let s = this.b0[o]; for (let i = 0, j = o * n; i < n; i++, j++) s += x[i] * this.w0[j]; hidden[o] = gelu(s); hidden[o] *= this.w1[o]; score += hidden[o]; }
    return { score, hidden }; // hidden은 점수에 보탠 몫
  }
}

export class Brain {
  // encode(줄들) → 줄마다 { layers, norms, edges, T }
  constructor(tables, buffer, encode) {
    this.weights = new Weights(buffer); this.encode = encode; this.tables = tables;
    this.evidence = new Evidence(tables); this.tokens = new Tokenizer(tables.vocab);
    this.pruner = new Judge(this.weights, 'pruner'); this.head = new Judge(this.weights, 'head-0');
    this.type = this.weights.read('type'); this.position = this.weights.read('position');
    ({ policy: this.policy, pool: this.pool } = this.weights.info);
  }
  embed(ids) {
    const x = new Float32Array(ids.length * 128), row = new Float32Array(128);
    ids.forEach((id, t) => { this.weights.read('word', row, id * 128, 128); for (let k = 0; k < 128; k++) x[t * 128 + k] = row[k] + this.type[k] + this.position[t * 128 + k]; });
    return x;
  }
  async score(raw, before) {
    const list = candidates(raw), { mean, std, baseSize } = this.weights.info.normalization, around = lexical(before.slice(-48));
    const stats = this.evidence.rows(raw, before, list).map((v) => Float32Array.from(v, (x, i) => i >= baseSize + 20 ? 0 : (x - mean[i]) / std[i]));
    const mixed = list.slice(2).map((c, i) => {
      const x = new Float32Array(1147); x.set(stats[i + 2]); x.set(lexical(c.text), 122); x.set(around, 634); x[1146] = i / Math.max(1, list.length - 2);
      return { i: i + 2, ...this.pruner.run(x) };
    });
    const kept = [0, 1, ...mixed.slice().sort((a, b) => b.score - a.score).slice(0, this.pool).map((m) => m.i)];
    const ids = (s) => this.tokens.encode(s), front = [2, ...ids('앞 문맥: ' + before), 3], back = [3, ...ids('물리 키: ' + raw), 3];
    const rows = kept.map((i) => [...front, ...ids('다음 어절: ' + list[i].text), ...back]);
    const started = performance.now(), encoded = await this.encode(rows.map((r) => this.embed(r))), encoderMs = performance.now() - started;
    const features = encoded.map((e) => e.layers.subarray(11 * 256)), shared = normed(features[0].map((v, k) => (v + features[1][k]) / 2));
    const scores = Array(list.length).fill(OUT), judged = kept.map((i, r) => {
      const x = new Float32Array(1661); x.set(normed(features[r])); x.set(shared, 256); x.set(stats[i], 512); x[634 + Math.min(i, 2)] = 1; x.set(around, 637); x.set(lexical(list[i].text), 1149);
      const { score, hidden } = this.head.run(x); scores[i] = score; return hidden;
    });
    if (CHAT[raw]) {
      const letter = before.match(/([A-Za-zㄱ-ㅣ가-힣])[^A-Za-zㄱ-ㅣ가-힣]*$/)?.[1];
      if (!letter) scores[1] = Math.max(...scores) + 1; else if (letter > '\x7f') scores[1] += CHAT[raw];
    }
    return { list, scores, encoderMs, detail: { kept, mixed, encoded, judged, tokens: rows.map((r) => r.map((id) => this.tokens.words[id])) } };
  }
  // 띄어쓰기를 누르면 방금 본 낱말을 다시 묻습니다. 같은 입력은 다시 계산하지 않습니다.
  async decide(raw, before) {
    const key = raw + '\n' + before;
    if (this.last?.key !== key) this.last = { key, value: await this.compute(raw, before) };
    return this.last.value;
  }
  async compute(raw, before) {
    const full = await this.score(raw, before), { list, scores } = full, tail = raw.match(/[zgbn]{2,}$/);
    if (tail?.index) { // 뒤에 붙은 ㅋㅋ·ㅎㅎ·ㅠㅠ는 떼고 한 번 더 봅니다.
      const picked = choose(scores, this.policy);
      if (picked && !(picked > 1 && list[picked].boundary < tail.index)) {
        const body = await this.score(raw.slice(0, tail.index), before), i = choose(body.scores, this.policy);
        full.encoderMs += body.encoderMs;
        if (i > 1 && /^[가-힣]{2,}$/.test(body.list[i].text.slice(body.list[i].boundary))) {
          const top = Math.max(scores[0], scores[1]), base = Math.max(body.scores[0], body.scores[1]);
          for (let k = 2; k < scores.length; k++) scores[k] = (k < body.scores.length ? body.scores[k] : body.scores[0]) - base + top;
        }
      }
    }
    full.selected = choose(scores, this.policy);
    const top = Math.max(...scores), e = scores.map((s) => Math.exp(s - top)), sum = e.reduce((a, b) => a + b);
    full.probabilities = e.map((v) => v / sum);
    return full;
  }
  // 앱이 화면에 보여 줄 말. by는 마지막에 정한 쪽입니다.
  async read(raw, before, complete) {
    before = before.normalize('NFC').slice(-120);
    const list = candidates(raw), { english, korean } = this.tables, started = performance.now();
    const keys = rules.lateShift(raw, before), result = await this.decide(keys, before);
    result.list = list;
    const named = rules.name(raw, before, list, korean);
    let index = result.selected, by = 'model', confidence = result.probabilities[index];
    if (named !== null) { index = named; by = 'name'; confidence = 0; }
    else if (rules.doubledWord(keys, before, english, korean)) { index = 1; by = 'word'; confidence = 1; }
    else { const a = rules.acronym(raw, index, list, complete); if (a !== null) { index = a; by = 'acronym'; confidence = .9; } }
    // 띄어쓰기처럼 이미 계산한 값을 다시 쓰면 처음 계산한 시간을 남깁니다.
    if (result === this.last?.value) this.last.ms ??= performance.now() - started;
    return { ...result, raw, index, by, confidence, text: list[index].text, ms: this.last.ms };
  }
}
