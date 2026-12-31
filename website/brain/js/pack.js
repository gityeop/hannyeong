// 계산 결과를 화면이 쓰는 작은 꾸러미로 바꿉니다. 값은 모두 모델에서 나온 것이고, 0~255로 줄였을 뿐입니다.
import { LAYERS, WIDTH, EDGES } from './encoder.js?v=20270101';
export const FILTER_ROWS = 14;
const byte = (v) => v < 0 ? 0 : v > 255 ? 255 : Math.round(v);

export function pack(r, scale) {
  const { kept, mixed, encoded, judged, tokens } = r.detail, rows = kept.length;
  const z = new Uint8Array(rows * LAYERS * WIDTH), e = new Uint8Array(rows * LAYERS * EDGES * 3), T = encoded.map((x) => x.T), wide = Math.max(...T), n = new Uint8Array(rows * LAYERS * wide), h = new Uint8Array(rows * 128);
  encoded.forEach((x, k) => {
    // 뉴런: 평소 평균에서 표준편차 몇 배만큼 벗어났는지. 128이 평소, 한 칸이 1/32배.
    for (let i = 0; i < LAYERS * WIDTH; i++) z[k * LAYERS * WIDTH + i] = byte(128 + (x.layers[i] - scale[i]) / scale[LAYERS * WIDTH + i] * 32);
    for (let i = 0; i < x.edges.length; i++) e[k * LAYERS * EDGES * 3 + i] = i % 3 === 2 ? byte(x.edges[i] * 255) : x.edges[i];
    for (let l = 0; l < LAYERS; l++) for (let t = 0; t < x.T; t++) n[(k * LAYERS + l) * wide + t] = byte(x.norms[l * x.T + t] / scale[2 * LAYERS * WIDTH + l] * 110);
    for (let i = 0; i < 128; i++) h[k * 128 + i] = byte(128 + judged[k][i] * 90);
  });
  const shown = mixed.slice().sort((a, b) => b.score - a.score).slice(0, FILTER_ROWS), p = new Uint8Array(shown.length * 128);
  shown.forEach((m, k) => { for (let i = 0; i < 128; i++) p[k * 128 + i] = byte(Math.abs(m.hidden[i]) * 90); });
  return {
    raw: r.raw, text: r.text, index: r.index, by: r.by, ms: r.ms, confidence: r.confidence, list: r.list.map((c) => c.text), starts: r.list.map((c) => c.boundary),
    scores: r.scores, probabilities: r.probabilities, kept, shown: shown.map((m) => m.i), T, wide, tokens, z, e, n, h, p,
  };
}
export const buffers = (m) => [m.z.buffer, m.e.buffer, m.n.buffer, m.h.buffer, m.p.buffer];
