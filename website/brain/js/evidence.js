// 모델이 글자 말고 함께 보는 숫자 122개: 글자 이어짐 통계, 앞 문맥의 한·영 비율, 홀로 남은 자모 등.
// 앱의 판정 코드와 같은 순서, 같은 계산입니다.
import { compose } from './hangul.js?v=20270101';

const utf8 = new TextEncoder();
const CRC = Uint32Array.from({ length: 256 }, (_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n; });
const crc32 = (s) => { let c = -1; for (const b of utf8.encode(s)) c = CRC[(c ^ b) & 255] ^ (c >>> 8); return (c ^ -1) >>> 0; };

// BLAKE2b, 4바이트 요약. 글쇠 1~3개에만 씁니다.
const IV = [0x6a09e667f3bcc908n, 0xbb67ae8584caa73bn, 0x3c6ef372fe94f82bn, 0xa54ff53a5f1d36f1n, 0x510e527fade682d1n, 0x9b05688c2b3e6c1fn, 0x1f83d9abfb41bd6bn, 0x5be0cd19137e2179n];
const SIGMA = ['0123456789abcdef', 'ea489fd61c02b753', 'b8c052fdae367194', '7931dcbe265a40f8', '905724afe1bc683d', '2c6a0b834d75fe19', 'c51fed4a0763928b', 'db7ec13950f4862a', '6fe9b308c2d714a5', 'a2847615fb9e3cd0']
  .map((row) => [...row].map((c) => parseInt(c, 16)));
const M64 = (1n << 64n) - 1n, rot = (x, n) => (x >> n | x << (64n - n)) & M64;
const digests = new Map();
function blake4(text) {
  let found = digests.get(text);
  if (found) return found;
  const bytes = utf8.encode(text), m = Array(16).fill(0n);
  bytes.forEach((b, i) => { m[i >> 3] |= BigInt(b) << BigInt((i & 7) * 8); });
  const h0 = IV[0] ^ 0x01010004n, v = [h0, ...IV.slice(1), ...IV];
  v[12] ^= BigInt(bytes.length); v[14] ^= M64;
  const mix = (a, b, c, d, x, y) => {
    v[a] = v[a] + v[b] + x & M64; v[d] = rot(v[d] ^ v[a], 32n); v[c] = v[c] + v[d] & M64; v[b] = rot(v[b] ^ v[c], 24n);
    v[a] = v[a] + v[b] + y & M64; v[d] = rot(v[d] ^ v[a], 16n); v[c] = v[c] + v[d] & M64; v[b] = rot(v[b] ^ v[c], 63n);
  };
  for (let r = 0; r < 12; r++) {
    const s = SIGMA[r % 10];
    [[0, 4, 8, 12], [1, 5, 9, 13], [2, 6, 10, 14], [3, 7, 11, 15], [0, 5, 10, 15], [1, 6, 11, 12], [2, 7, 8, 13], [3, 4, 9, 14]]
      .forEach(([a, b, c, d], i) => mix(a, b, c, d, m[s[i * 2]], m[s[i * 2 + 1]]));
  }
  const word = h0 ^ v[0] ^ v[8];
  found = [0n, 8n, 16n].map((n) => Number(word >> n & 255n));
  digests.set(text, found);
  return found;
}

const spellings = new Map();
// 1~4글자 조각을 512칸에 나눠 담은 철자 지문.
export function lexical(text) {
  let value = spellings.get(text);
  if (value) return value;
  const s = '^' + text + '$';
  value = new Float32Array(512);
  for (let width = 1; width <= 4; width++) for (let i = 0; i + width <= s.length; i++) {
    const code = crc32(s.slice(i, i + width));
    value[code % 512] += code >>> 9 & 1 ? 1 : -1;
  }
  let sum = 0; for (const x of value) sum += x * x;
  const n = Math.max(Math.sqrt(sum), 1e-12);
  for (let i = 0; i < 512; i++) value[i] /= n;
  if (spellings.size > 600) spellings.clear();
  spellings.set(text, value);
  return value;
}

const count = (text, pattern) => (text.match(pattern) || []).length;
const TOKENS = /[A-Za-z]+|[가-힣]+/g;
const isC = (c) => c >= 'ㄱ' && c <= 'ㅎ', isV = (c) => c >= 'ㅏ' && c <= 'ㅣ', isS = (c) => c >= '가' && c <= '힣';

function jamo(text) {
  const n = Math.max(1, text.length), left = [...text].map((c) => isC(c) || isV(c)), total = left.filter(Boolean).length;
  let longest = 0, run = 0, repeat = 0;
  left.forEach((yes, i) => { run = yes ? run + 1 : 0; longest = Math.max(longest, run); if (yes && i && text[i] === text[i - 1]) repeat++; });
  return [count(text, /[ㄱ-ㅎ]/g) / n, count(text, /[ㅏ-ㅣ]/g) / n, longest / n, +(left[0] === true), +(left[text.length - 1] === true), +(total > 0 && total === text.length), repeat / n];
}

export class Evidence {
  constructor({ language, suffixes }) { this.data = language; this.suffixes = suffixes; }

  word(word, english) { // 이 글쇠 줄이 그 언어답게 이어지는 정도 (1~4글자)
    const key = (english ? 'e' : 'k') + word;
    let v = this.memo.get(key);
    if (v) return v;
    const lang = this.data[english ? 'en' : 'ko'], w = english ? word.toLowerCase() : word;
    v = [];
    for (let order = 1; order <= 4; order++) {
      const grams = lang.grams[order], contexts = lang.contexts[order], s = '^'.repeat(order - 1) + w + '$';
      let sum = 0, n = 0;
      for (let end = order; end <= s.length; end++, n++) {
        const gram = s.slice(end - order, end);
        sum += Math.log(((grams[gram] || 0) + .25) / ((contexts[gram.slice(0, -1)] || 0) + .25 * 53));
      }
      v.push(sum / n);
    }
    v.push(Math.log1p(lang.words[w] || 0));
    this.memo.set(key, v);
    return v;
  }

  language(word, english, hangul) {
    const text = (english ? word : hangul).toLowerCase();
    return [...this.word(word, english), +english, Math.log1p(word.length), Math.log1p(this.tokens.filter((t) => t.toLowerCase() === text).length), ...this.context];
  }

  rows(raw, before, list) {
    this.memo = new Map();
    this.tokens = before.match(TOKENS) || [];
    this.context = [];
    for (const part of [before, before.slice(-24), this.tokens.at(-1) || '']) {
      const h = count(part, /[가-힣]/g), l = count(part, /[A-Za-z]/g), total = Math.max(1, h + l);
      this.context.push(h / total, l / total);
    }
    this.context.push(Math.log1p(before.length));
    const n = raw.length, hangul = compose(raw), whole = [...this.language(raw, true, hangul), ...this.language(raw, false, hangul)], wholeJ = jamo(hangul);
    const latin = this.tokens.filter((t) => /[A-Za-z]/.test(t)), korean = this.tokens.filter((t) => isS(t[0]));
    const wholeEn = this.word(raw, true), wholeKo = this.word(raw, false);
    return list.map(({ boundary: b }) => {
      const prefix = raw.slice(0, b), suffix = raw.slice(b), tail = suffix ? compose(suffix) : '';
      const v = [...whole, ...this.word(prefix, true), ...this.word(prefix, false), ...this.word(suffix, true), ...this.word(suffix, false)];
      v.push(+(b === n), +(b === 0), +(b > 0 && b < n), b / n, Math.log1p(b), Math.log1p(n - b), +(!!prefix && latin.some((t) => t.toLowerCase() === prefix.toLowerCase())),
        Math.log1p(this.suffixes[suffix] || 0), [...tail].filter((c) => !isS(c)).length / Math.max(1, tail.length), +(!!prefix && korean.includes(compose(prefix))));
      const hashed = Array(32).fill(0);
      for (let width = 1; width <= 3; width++) for (let i = 0; i + width <= suffix.length; i++) {
        const [x, y, z] = blake4(suffix.slice(i, i + width));
        hashed[(x | y << 8) % 32] += (z % 2 ? 1 : -1) / Math.max(1, suffix.length);
      }
      const tailJ = jamo(tail), en = this.word(prefix, true);
      v.push(...hashed, ...wholeJ, ...tailJ.map((t, i) => t - wholeJ[i]), en[2] - wholeEn[2], en[4] - wholeEn[4], wholeKo[2] - en[2], this.rarest(prefix),
        +/[aeiou]$/i.test(prefix), Math.max(0, ...(prefix.match(/[^aeiou]+/gi) || []).map((m) => m.length)) / Math.max(1, prefix.length));
      for (let i = 0; i < 10; i++) v.push(0);
      return v;
    });
  }

  rarest(text) { // 앞부분에서 영어로 가장 어색한 세 글자
    if (!text) return 0;
    const { grams, contexts } = this.data.en, s = '^^' + text.toLowerCase() + '$';
    let least = Infinity;
    for (let i = 3; i <= s.length; i++) least = Math.min(least, Math.log(((grams[3][s.slice(i - 3, i)] || 0) + .25) / ((contexts[3][s.slice(i - 3, i - 1)] || 0) + .25 * 53)));
    return least;
  }
}
