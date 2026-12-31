// 글쇠를 받아 모델 워커에 넘기고, 돌아온 실제 값을 화면에 올립니다.
import { Scene, STAGES } from './scene.js?v=20270101';
import { compose, jamoOf, keysFor } from './hangul.js?v=20270101';
import { Sound } from './sound.js?v=20270101';

const $ = (id) => document.getElementById(id), reduced = matchMedia('(prefers-reduced-motion: reduce)');
const SAMPLES = ['ktx 예매했어 부산역에 두 시 도착이야', 'ppt 다 만들었으면 pdf로 보내 줘', '이번 영화는 cgv에서 볼까 ott로 볼까', 'PR 올렸어요 CI 통과하면 봐 주세요'];
const SIZES = { weights: 19857847, tables: 1311347 };
const touch = matchMedia('(pointer: coarse)').matches || innerWidth < 700; document.body.classList.toggle('touch', touch);

let scene, ready = false, loading = 0, failed = false, serial = 0, demo = null; // demo: 재생 중이거나 막 재생한 예시. 'live' 또는 'recorded'
const sound = new Sound();
// 앱처럼: 낱말의 첫 글자는 최근에 친 말로 먼저 보여 주고, 모델의 답이 오면 바꿉니다.
let words = [], raw = '', shown = null, start = null, recent = [], prefers = 'en', pending = new Map();
const korean = (t) => /[가-힣ㄱ-ㅣ]/.test(t);
const place = (key) => { for (const [i, row] of ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'].entries()) { const x = row.indexOf(key.toLowerCase()); if (x >= 0) return (x + i * .4) / 4.5 - 1; } return 0; };
const project = () => start === null ? raw : raw.slice(0, start) + compose(raw.slice(start));

/* 화면 글 */
const el = (kind, text) => { const s = document.createElement('span'); s.className = kind; s.textContent = text; return s; };
function parts(text, extra) { return (text.match(/[가-힣ㄱ-ㅣ]+|[^가-힣ㄱ-ㅣ]+/g) || []).map((t) => el(`${korean(t) ? 'ko' : 'en'} ${extra}`, t)); }
// 줄이 넘치지 않을 만큼만, 가장 최근 글을 보여 줍니다.
let room = 40; const wide = (t) => { let w = 0; for (const c of t) w += c > '\x7f' ? .94 : c === ' ' ? .24 : /[mwMW]/.test(c) ? .88 : /[iljtfrI.]/.test(c) ? .36 : .6; return w; };
const caret = document.createElement('span'); caret.className = 'caret';
function draw() {
  const list = []; let left = room - (raw ? wide(shown) : 0), from = words.length; while (from && (left -= wide(words[from - 1].text) + .24) > 0) from--;
  if (from === words.length && words.length && !raw) from--;
  for (const w of words.slice(from)) { const box = el('word', ''); box.append(...parts(w.text, `set${w.pop ? ' pop' : ''}`)); if (w.sep.trim()) box.append(el('en set', w.sep.trim())); list.push(box); if (w.sep.includes(' ')) list.push(' '); w.pop = false; }
  if (raw) { const box = el('word', ''); box.append(...parts(shown, 'now'), caret); list.push(box); }
  else { if (!list.length) list.push(el('hint', '한영키 없이 그냥 치세요')); list.push(caret); }
  $('text').replaceChildren(...list); caret.classList.remove('off'); still = 0;
}
let still = 0; setInterval(() => { if (!document.hidden && !demo && !reduced.matches && still++ < 40) caret.classList.toggle('off'); }, 560);
function status() { // 보여 줄 것이 있을 때만 씁니다.
  $('status').textContent = failed ? '모델을 받지 못했어요. 새로고침해 주세요.' : ready ? '' : `모델 받는 중 ${Math.round(loading * 100)}%`; if (demo === 'recorded') $('status').textContent += ($('status').textContent ? ' · ' : '') + '미리 계산한 실제 값';
}
const speed = (r) => { $('ms').innerHTML = r ? `계산 <b>${r.ms < 10 ? r.ms.toFixed(1) : Math.round(r.ms)}</b>ms` : ''; };

/* 글쇠 */
function press(key) { // 글자 하나
  if (!raw) { start = prefers === 'ko' ? 0 : null; }
  raw += key; shown = project();
  const id = ++serial; scene?.press(id, key, jamoOf(key)); sound.key(scene?.energy || 0, place(key)); wake();
  worker.postMessage({ op: 'read', id, raw }); pending.set(id, { raw }); draw();
}
function separate(sep) {
  if (!raw) { if (words.length) { words.at(-1).sep += sep; worker.postMessage({ op: 'add', sep }); draw(); } return; }
  const id = ++serial, word = { text: shown, sep, raw }; words.push(word); pending.set(id, { raw, word }); scene?.press(id, ' ', ''); sound.space(); wake();
  worker.postMessage({ op: 'commit', id, raw, sep }); raw = ''; shown = ''; start = null; draw();
}
function back() {
  sound.erase(); scene?.actors.erase(); wake();
  if (raw) { raw = raw.slice(0, -1); if (!raw) start = null; else if (start !== null && start >= raw.length) start = null; shown = project(); if (raw) { const id = ++serial; scene?.press(id, raw.at(-1), jamoOf(raw.at(-1)), true); worker.postMessage({ op: 'read', id, raw }); pending.set(id, { raw }); } }
  else if (words.length) { const w = words.at(-1); if (w.sep) w.sep = w.sep.slice(0, -1); else { w.text = [...w.text].slice(0, -1).join(''); w.partial = true; } if (!w.text) { words.pop(); lean(); } worker.postMessage({ op: 'erase' }); }
  if (!raw && !words.length) scene?.clear(); // 다 지우면 마지막 답도 남기지 않습니다.
  draw();
}
// 지운 글자에 대한 늦은 답은 버립니다.
const forget = () => { for (const [id, p] of pending) if (!words.includes(p.word)) pending.delete(id); };
const written = (list = words) => list.map((w) => w.text + w.sep).join('');
function wipe(line, held) { // ⌥⌫는 띄어쓰기 기준 낱말 하나, ⌘⌫는 줄 전체. held: 꾹 누르는 동안에는 소리와 움찔을 되풀이하지 않습니다.
  if (!raw && !words.length) return;
  if (line) clear();
  else {
    const composing = !!raw; let found = composing; raw = ''; shown = ''; start = null;
    for (let w; (w = words.at(-1)); words.pop()) {
      const keep = found ? w.sep.lastIndexOf(' ') + 1 : w.sep.trimEnd().lastIndexOf(' ') + 1;
      if (keep) { w.sep = w.sep.slice(0, keep); break; }
      found = true;
    }
    forget(); lean(); worker.postMessage({ op: 'cut', composing }); scene?.clear(); speed(null); draw(); if (words.length) recall(words.at(-1), serial);
  }
  if (!held) { sound.erase(); scene?.actors.erase(); } wake();
}
function recall(w, at) { // 모델을 남은 마지막 낱말을 읽은 모습으로 되돌립니다. 그사이 더 치거나 지우면 그만둡니다.
  const { text, sep } = w, settling = [...pending.values()].some((p) => p.word);
  setTimeout(() => {
    if (failed || raw || serial !== at || words.at(-1) !== w || w.sep !== sep || w.partial) return;
    if (settling || w.text !== text) return recall(w, at);
    const id = ++serial; scene?.press(id, w.raw.at(-1), jamoOf(w.raw.at(-1)), true); pending.set(id, {}); worker.postMessage({ op: 'recall', id, raw: w.raw, before: written(words.slice(0, -1)) }); wake();
  }, 120);
}
function clear() { words = []; raw = ''; shown = ''; start = null; recent = []; prefers = 'en'; pending.clear(); worker.postMessage({ op: 'reset' }); scene?.clear(); speed(null); draw(); wake(); }

function answer({ type, id, result: r }) {
  const p = pending.get(id); if (!p) return; pending.delete(id);
  scene?.data(id, r); speed(r); wake();
  if (type === 'read') { if (p.raw === raw) { start = r.index === 0 ? null : r.starts[r.index]; shown = r.text; draw(); } return; }
  if (type === 'commit') settle(id, p.word, r);
}
function lean() { // 남아 있는 낱말만으로 최근에 친 말을 다시 셉니다.
  recent = []; prefers = 'en';
  for (const { language } of words) if (language) { recent = [...recent, language].slice(-4); const k = recent.filter((l) => l === 'ko').length; if (k * 2 !== recent.length) prefers = k * 2 > recent.length ? 'ko' : 'en'; }
}
function settle(id, word, r) {
  word.language = r.raw.length >= 3 && r.confidence >= .95 ? (r.index === 0 ? 'en' : r.index === 1 ? 'ko' : null) : null; lean();
  const lane = r.index === 0 ? 'e' : r.index === 1 ? 'k' : 'm';
  word.text = r.text; word.pop = true; scene?.lock(id, lane); draw(); $('said').textContent = r.text;
}

/* 워커 */
const worker = new Worker(new URL('./brain.worker.js?v=20270101', import.meta.url), { type: 'module' });
worker.onmessage = ({ data }) => {
  if (data.type === 'progress') { loading = data.value; status(); }
  else if (data.type === 'ready') { ready = true; scene?.actors.greet(); wake(); document.documentElement.dataset.ready = data.seconds.toFixed(2); document.documentElement.dataset.workers = data.count; status(); }
  else if (data.type === 'failed') { console.error(data.message); if (!ready) failed = true; status(); }
  else if (data.type === 'skipped') { pending.delete(data.id); scene?.skip(data.id); }
  else answer(data);
};
const cores = navigator.hardwareConcurrency || 4, small = (navigator.deviceMemory || 8) <= 4;
worker.postMessage({ op: 'start', sizes: SIZES, count: Math.max(1, Math.min(touch || small ? 3 : 6, cores - 2)) });

/* 예시 문장: 눌렀을 때만 재생합니다. 모델을 받는 중이면 미리 계산한 실제 값으로 보여 줍니다. */
let turn = 0; const saved = new Map(), wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function recorded(i) {
  const buffer = await new Response((await fetch(new URL(`../model/sample-${i + 1}.bin.gz?v=20270101`, import.meta.url))).body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer(), size = new Uint32Array(buffer, 0, 1)[0];
  const steps = JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 4, size))); for (const s of steps) for (const k of ['z', 'e', 'n', 'h', 'p']) s[k] = new Uint8Array(buffer, 4 + size + s[k][0], s[k][1]);
  return steps;
}
const mark = (i) => [...$('samples').children].forEach((b, k) => b.setAttribute('aria-pressed', k === i));
const beat = (key, before) => key === ' ' ? 70 + Math.random() * 50 : (key === before ? 74 : 46) + Math.random() ** 2 * 96; // 사람이 빠르게 치는 간격
async function perform(i) {
  const mine = ++turn, live = ready, gone = () => turn !== mine; demo = live ? 'live' : 'recorded'; clear(); mark(i); status();
  if (live) {
    let last = ''; await wait(140);
    for (const w of SAMPLES[i].split(' ')) { const [, word, mark] = w.match(/^(.*?)([?.!,]?)$/); for (const key of keysFor(word)) { await wait(beat(key, last)); if (gone()) return; press(last = key); } if (mark) { await wait(beat(' ')); if (gone()) return; separate(mark); } await wait(beat(' ')); if (gone()) return; separate(' '); await wait(120 + Math.random() * 130); if (gone()) return; }
  } else {
    if (!saved.has(i)) saved.set(i, recorded(i)); let steps, word; try { steps = await saved.get(i); } catch (error) { saved.delete(i); console.error(error); if (!gone()) { demo = null; mark(-1); status(); } return; }
    let last = '';
    for (const s of steps) {
      await wait(beat(s.key, last)); if (gone()) return; last = s.key; const id = ++serial; scene?.press(id, s.key, s.key === ' ' ? '' : jamoOf(s.key));
      if (s.key === ' ') { sound.space(); word = { text: s.text, sep: s.sep, raw: s.raw }; words.push(word); raw = shown = ''; } else { raw = s.raw; shown = s.text; start = s.index === 0 ? null : s.starts[s.index]; sound.key(scene?.energy || 0, place(s.key)); }
      scene?.data(id, s); draw(); wake(); if (s.key === ' ') { settle(id, word, s); await wait(120 + Math.random() * 130); }
      if (gone()) return;
    }
  }
  mark(-1);
}
function takeOver(keep) { // 치기 시작하면 바로 넘겨줍니다. keep: 지울 때는 재생하던 글을 남깁니다.
  if (!demo) return; turn++; const played = demo === 'recorded'; demo = null; mark(-1);
  if (!keep) clear(); else if (played) worker.postMessage({ op: 'reset', text: written() }); status();
}

/* 물리 글쇠: 한글 입력기가 켜져 있어도 자리(code)로 받습니다. */
const MARKS = { Period: ['.', '>'], Comma: [',', '<'], Slash: ['/', '?'], Digit1: ['1', '!'], Minus: ['-', '_'], Quote: ["'", '"'], Semicolon: [';', ':'] };
addEventListener('keydown', (e) => {
  const c = e.code;
  if (c === 'Backspace' && !e.ctrlKey && e.metaKey !== e.altKey && !(e.metaKey && e.shiftKey)) { e.preventDefault(); takeOver(true); return wipe(e.metaKey, e.repeat); }
  if (e.metaKey || e.ctrlKey || e.altKey) return; const onButton = e.target.closest?.('button, a');
  if (c === 'Tab' || (onButton && (c === 'Enter' || c === 'Space'))) return;
  let act;
  if (/^Key[A-Z]$/.test(c)) { const k = c[3], big = e.shiftKey !== e.getModifierState('CapsLock'); act = () => press(big ? k : k.toLowerCase()); }
  else if (c === 'Space' || c === 'Enter') act = () => separate(' ');
  else if (c === 'Backspace') act = back;
  else if (c === 'Escape') act = clear;
  else if (MARKS[c]) act = () => separate(MARKS[c][+e.shiftKey]);
  else if (/^Digit\d$/.test(c) && !e.shiftKey) act = () => separate(c[5]);
  if (!act) return; e.preventDefault(); takeOver(c === 'Backspace'); act(); onButton?.blur?.();
  document.querySelector(`.keys [data-code="${c}"]`)?.classList.add('down');
});
addEventListener('keyup', (e) => document.querySelector(`.keys [data-code="${e.code}"]`)?.classList.remove('down'));

/* 화면 글쇠 */
let shift = false;
function keyboard() {
  const rows = ['qwertyuiop', 'asdfghjkl', '⇧zxcvbnm⌫'].map((r) => [...r]); rows.push(['.', ' ', '?']);
  $('keys').replaceChildren(...rows.map((row) => {
    const d = document.createElement('div');
    for (const k of row) {
      const b = document.createElement('button'); b.type = 'button'; b.tabIndex = -1; const letter = /[a-z]/.test(k);
      if (letter) { const v = shift ? k.toUpperCase() : k; b.append(jamoOf(v), Object.assign(document.createElement('i'), { textContent: v })); b.dataset.code = 'Key' + k.toUpperCase(); }
      else if (k === ' ') { b.className = 'space'; b.textContent = '띄어쓰기'; } else { b.className = 'wide'; b.textContent = k; if (k === '⇧') { b.setAttribute('aria-pressed', shift); b.ariaLabel = 'Shift'; } if (k === '⌫') b.ariaLabel = '지우기'; }
      b.dataset.key = k; d.append(b);
    }
    return d;
  }));
}
let repeat;
$('keys').addEventListener('pointerdown', (e) => {
  const b = e.target.closest('button'); if (!b) return; e.preventDefault(); const k = b.dataset.key; takeOver(k === '⌫'); b.classList.add('down');
  if (k === '⇧') { shift = !shift; return keyboard(); }
  if (k === '⌫') { back(); clearTimeout(repeat); const again = () => { back(); repeat = setTimeout(again, 90); }; repeat = setTimeout(again, 420); return; }
  if (/[a-z]/.test(k)) { press(shift ? k.toUpperCase() : k); if (shift) { shift = false; keyboard(); } } else separate(k);
});
for (const n of ['pointerup', 'pointercancel']) addEventListener(n, () => { clearTimeout(repeat); document.querySelectorAll('.keys .down').forEach((b) => b.classList.remove('down')); });
$('keys').addEventListener('contextmenu', (e) => e.preventDefault());

$('samples').append(...SAMPLES.map((s, i) => { const b = document.createElement('button'); b.type = 'button'; b.append(...s.split(' ').flatMap((w) => [...parts(w, ''), ' '])); b.onclick = () => { perform(i); b.blur(); }; return b; }));
$('sound').onclick = (e) => { const on = sound.toggle(); $('sound').setAttribute('aria-pressed', on); $('sound').setAttribute('aria-label', on ? '소리 끄기' : '소리 켜기'); };

/* 가리키면 한 줄 */
const canvas = $('stage'), tip = $('tip');
function hint(e) {
  if (!scene?.VP) return; const i = scene.pick(e.clientX, e.clientY); scene.pointer = [e.clientX / innerWidth * 2 - 1, e.clientY / innerHeight * 2 - 1]; wake();
  if (i < 0) { tip.hidden = true; return; } const s = STAGES[i]; tip.hidden = false; tip.firstChild.textContent = s.name; tip.lastChild.textContent = s.line;
  const w = tip.offsetWidth, h = tip.offsetHeight; tip.style.left = Math.max(12, Math.min(innerWidth - w - 12, e.clientX - w / 2)) + 'px'; tip.style.top = Math.max(76, e.clientY - h - 22) + 'px';
}
canvas.addEventListener('pointermove', (e) => { if (e.pointerType !== 'touch') hint(e); });
canvas.addEventListener('pointerdown', (e) => { hint(e); clearTimeout(hint.t); if (e.pointerType === 'touch') hint.t = setTimeout(() => { tip.hidden = true; }, 2600); });
canvas.addEventListener('pointerleave', () => { tip.hidden = true; if (scene) scene.pointer = [0, 0]; wake(); });

/* 시작 */
function resize(_, view = scene) {
  const w = innerWidth, h = innerHeight, upright = touch && w < h, low = touch && h < 560, clampTo = (v, a, b) => Math.max(a, Math.min(b, v)), side = w <= 760 ? 20 : 32;
  const unit = upright ? clampTo(Math.min(w * .031, h * .0145), 8, 20) : low ? 8 : clampTo(Math.min(w * .0205, h * .033), 12, 44), across = 11.6 * unit;
  document.body.style.setProperty('--stage', upright || low ? '0px' : `${Math.round(across + 34)}px`);
  const box = $('text').getBoundingClientRect(), size = parseFloat(getComputedStyle($('text')).fontSize), top = document.querySelector('main').getBoundingClientRect().top; room = box.width / size * (upright ? 2.6 : low ? .92 : 1.85);
  const actors = upright ? { x: w / 2, y: top - 4, unit, spread: w * .29 / unit, tilt: .2 } : low ? { x: 20 + across / 2, y: top - 4, unit, spread: 3 } : { x: side + across / 2 + 4, y: h - 26 - unit, unit, spread: 3 };
  view?.resize(w, h, { top: low ? 12 : touch ? 64 : 84, bottom: h - top + (upright ? unit * 3.4 : 0), side: touch ? 8 : 24, actors }); draw(); wake();
}
// 움직일 것이 있을 때만 매 장 그립니다. 쉴 때는 아주 천천히, 탭이 가려지면 멈춥니다.
let asked = 0, timer = 0, last = 0;
function tick(now) { asked = 0; if (last) scene.frame((now - last) / 1000); last = now; const pace = scene.pace; if (pace >= 60) asked = requestAnimationFrame(tick); else if (pace && !document.hidden) timer = setTimeout(() => { asked = requestAnimationFrame(tick); }, 1000 / pace - 8); }
function wake() { if (!scene) return; scene.idle = 0; if (!asked) { clearTimeout(timer); if (performance.now() - last > 60) last = performance.now() - 16; asked = requestAnimationFrame(tick); } }
document.addEventListener('visibilitychange', () => { if (document.hidden) clearTimeout(timer); else wake(); });
keyboard(); draw(); status();
(async () => {
  await document.fonts.load('700 46px "Hannyeong KR"', '한A').catch(() => {}); let made;
  try { made = await Scene.load(canvas, { reduced: reduced.matches, touch }); } catch (error) { console.error(error); $('status').textContent = '이 브라우저에서는 화면을 그릴 수 없어요.'; return; }
  resize(null, made); await made.warm(); scene = made; scene.onWord = (lane) => sound.word(lane !== 'e');
  addEventListener('resize', resize); reduced.addEventListener('change', () => { scene.reduced = reduced.matches; wake(); }); wake();
  document.documentElement.dataset.first = (performance.now() / 1000).toFixed(2);
  // 확인용. 화면에는 영향을 주지 않습니다.
  window.hannyeong = { scene, sound, state: () => ({ text: written() + (raw ? shown : ''), raw, demo, ready, pending: pending.size, fps: scene.fps, quality: scene.quality, pace: scene.pace }) };
})();
