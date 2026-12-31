// 두벌식 조합. 앱이 쓰는 libhangul(자판 "2")과 같은 결과를 냅니다.
const LEAD = [...'ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ'], VOWEL = [...'ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ'];
const TAIL = ['', ...'ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ'];
const KEY = {};
[...'rRseEfaqQtTdwWczxvg'].forEach((k, i) => { KEY[k] = LEAD[i]; });
Object.assign(KEY, { k: 'ㅏ', o: 'ㅐ', i: 'ㅑ', O: 'ㅒ', j: 'ㅓ', p: 'ㅔ', u: 'ㅕ', P: 'ㅖ', h: 'ㅗ', y: 'ㅛ', n: 'ㅜ', b: 'ㅠ', m: 'ㅡ', l: 'ㅣ' });
for (const c of 'abcdefghijklmnopqrstuvwxyz') KEY[c.toUpperCase()] ??= KEY[c];
export const jamoOf = (key) => KEY[key];
const V2 = { ㅗㅏ: 'ㅘ', ㅗㅐ: 'ㅙ', ㅗㅣ: 'ㅚ', ㅜㅓ: 'ㅝ', ㅜㅔ: 'ㅞ', ㅜㅣ: 'ㅟ', ㅡㅣ: 'ㅢ' };
const T2 = { ㄱㅅ: 'ㄳ', ㄴㅈ: 'ㄵ', ㄴㅎ: 'ㄶ', ㄹㄱ: 'ㄺ', ㄹㅁ: 'ㄻ', ㄹㅂ: 'ㄼ', ㄹㅅ: 'ㄽ', ㄹㅌ: 'ㄾ', ㄹㅍ: 'ㄿ', ㄹㅎ: 'ㅀ', ㅂㅅ: 'ㅄ' };
const split = Object.fromEntries(Object.entries(T2).map(([pair, one]) => [one, pair]));

export function compose(raw) {
  let out = '', l = '', v = '', t = '';
  const flush = () => {
    if (l && v) out += String.fromCharCode(0xac00 + (LEAD.indexOf(l) * 21 + VOWEL.indexOf(v)) * 28 + TAIL.indexOf(t));
    else out += l || v || t;
    l = v = t = '';
  };
  for (const key of raw) {
    const j = KEY[key];
    if (!j) throw new Error('letters only');
    if (VOWEL.includes(j)) {
      if (t) { // 받침이 다음 글자의 첫소리로 넘어갑니다.
        const pair = split[t], next = pair ? pair[1] : t;
        t = pair ? pair[0] : '';
        flush(); l = next; v = j;
      } else if (v) { if (V2[v + j]) v = V2[v + j]; else { flush(); v = j; } } else v = j;
    } else if (l && v) {
      if (!t && TAIL.includes(j)) t = j;
      else if (t && T2[t + j]) t = T2[t + j];
      else { flush(); l = j; }
    } else if (l && !v && !t && T2[l + j]) t = T2[l + j], l = ''; // 모음 없이 겹친 자음: ㄳ, ㄺ
    else { flush(); l = j; }
  }
  flush();
  return out;
}

// 후보: 전부 영어, 전부 한글, 그리고 앞은 영어 뒤는 한글인 모든 자리.
export function candidates(raw) {
  const rows = [{ text: raw, boundary: raw.length }, { text: compose(raw), boundary: 0 }];
  for (let b = 1; b < raw.length; b++) rows.push({ text: raw.slice(0, b) + compose(raw.slice(b)), boundary: b });
  return rows;
}

// 한글을 친 글쇠로 되돌립니다.
const keyOf = Object.fromEntries(Object.entries(KEY).filter(([k]) => KEY[k.toLowerCase()] !== KEY[k] || k === k.toLowerCase()).map(([k, j]) => [j, k]));
const expand = (j) => [...(split[j] || Object.keys(V2).find((p) => V2[p] === j) || j)].map((c) => keyOf[c]).join('');
export function keysFor(text) {
  let keys = '';
  for (const c of text) {
    const i = c.charCodeAt(0) - 0xac00;
    if (i >= 0 && i < 11172) keys += expand(LEAD[Math.floor(i / 588)]) + expand(VOWEL[Math.floor(i / 28) % 21]) + (i % 28 ? expand(TAIL[i % 28]) : '');
    else keys += keyOf[c] || split[c] || V2[c] ? expand(c) : c;
  }
  return keys;
}
