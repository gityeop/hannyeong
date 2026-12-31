// 글쇠를 받아 모델 워커에 넘기고, 돌아온 실제 값을 화면에 올립니다.
import { Scene, STAGES } from './scene.js';
import { compose, jamoOf, keysFor } from './hangul.js';
import { Sound } from './sound.js';

const $ = (id) => document.getElementById(id), reduced = matchMedia('(prefers-reduced-motion: reduce)');
const SAMPLES = ['안녕 hello', '오늘 meeting 몇 시야', 'deploy 끝나면 알려줘', '새로운 idea 있어'];
const SIZES = { weights: 19857847, tables: 1311347 };
const touch = matchMedia('(pointer: coarse)').matches || innerWidth < 700; document.body.classList.toggle('touch', touch);

let scene, ready = false, loading = 0, failed = false, serial = 0, demo = null, demoSteps = null, lastTouch = performance.now(), sampleAt = 0;
const sound = new Sound();
// 앱처럼: 낱말의 첫 글자는 최근에 친 말로 먼저 보여 주고, 모델의 답이 오면 바꿉니다.
let words = [], raw = '', shown = null, start = null, recent = [], prefers = 'en', pending = new Map();
const korean = (t) => /[가-힣ㄱ-ㅣ]/.test(t);
const project = () => start === null ? raw : raw.slice(0, start) + compose(raw.slice(start));

/* 화면 글 */
const el = (kind, text) => { const s = document.createElement('span'); s.className = kind; s.textContent = text; return s; };
function parts(text, extra) { return (text.match(/[가-힣ㄱ-ㅣ]+|[^가-힣ㄱ-ㅣ]+/g) || []).map((t) => el(`${korean(t) ? 'ko' : 'en'} ${extra}`, t)); }
function draw() {
  const list = [];
  for (const w of words.slice(-14)) { list.push(...parts(w.text, `set${w.pop ? ' pop' : ''}`)); if (w.sep) list.push(el('en set', w.sep)); w.pop = false; }
  if (raw) list.push(...parts(shown, 'now'));
  if (!list.length) list.push(el('hint', '한영키 없이 그냥 치세요'));
  list.push(el('caret', '')); $('text').replaceChildren(...list); $('text').classList.toggle('short', $('text').scrollWidth <= $('text').clientWidth + 2);
}
function status() {
  for (const b of $('samples').children) b.disabled = !ready && b.textContent !== SAMPLES[0];
  $('status').textContent = failed ? `모델을 받지 못했어요. 새로고침해 주세요.${demo === 'recorded' ? ' · 미리 계산한 실제 값' : ''}` : ready ? (demo === 'recorded' ? '미리 계산한 실제 값' : '이 브라우저 안에서만 계산해요') : `모델 받는 중 ${Math.round(loading * 100)}%${demo === 'recorded' ? ' · 미리 계산한 실제 값' : ''}`;
}
const speed = (r) => { $('ms').innerHTML = r ? `계산 <b>${r.ms < 10 ? r.ms.toFixed(1) : Math.round(r.ms)}</b>ms` : ''; };

/* 글쇠 */
function press(key) { // 글자 하나
  if (!raw) { start = prefers === 'ko' ? 0 : null; }
  raw += key; shown = project();
  const id = ++serial; scene?.press(id, key, jamoOf(key)); sound.key(scene?.energy || 0);
  worker.postMessage({ op: 'read', id, raw }); pending.set(id, { raw }); draw(); look();
}
function separate(sep) {
  if (!raw) { if (words.length) { words.at(-1).sep += sep; worker.postMessage({ op: 'add', sep }); draw(); } return; }
  const id = ++serial, word = { text: shown, sep, raw }; words.push(word); pending.set(id, { raw, word }); scene?.press(id, ' ', '');
  worker.postMessage({ op: 'commit', id, raw, sep }); raw = ''; shown = ''; start = null; draw();
}
function back() {
  if (raw) { raw = raw.slice(0, -1); if (!raw) start = null; else if (start !== null && start >= raw.length) start = null; shown = project(); if (raw) { const id = ++serial; scene?.press(id, raw.at(-1), jamoOf(raw.at(-1))); worker.postMessage({ op: 'read', id, raw }); pending.set(id, { raw }); } }
  else if (words.length) { const w = words.at(-1); if (w.sep) w.sep = w.sep.slice(0, -1); else w.text = [...w.text].slice(0, -1).join(''); if (!w.text) words.pop(); worker.postMessage({ op: 'erase' }); }
  draw();
}
function clear() { words = []; raw = ''; shown = ''; start = null; recent = []; prefers = 'en'; pending.clear(); worker.postMessage({ op: 'reset' }); scene?.clear(); speed(null); draw(); }

function answer({ type, id, result: r }) {
  const p = pending.get(id); if (!p) return; pending.delete(id);
  scene?.data(id, r); speed(r);
  if (type === 'read') { if (p.raw === raw) { start = r.index === 0 ? null : r.starts[r.index]; shown = r.text; draw(); } return; }
  settle(id, p.word, r);
}
function settle(id, word, r) {
  const language = r.raw.length >= 3 && r.confidence >= .95 ? (r.index === 0 ? 'en' : r.index === 1 ? 'ko' : null) : null;
  if (language) { recent = [...recent, language].slice(-4); const k = recent.filter((l) => l === 'ko').length; if (k * 2 !== recent.length) prefers = k * 2 > recent.length ? 'ko' : 'en'; }
  const lane = r.index === 0 ? 'e' : r.index === 1 ? 'k' : 'm';
  word.text = r.text; word.pop = true; scene?.lock(id, lane); draw(); if (!demo) $('said').textContent = r.text;
  setTimeout(() => { sound.word(lane !== 'e'); hop(lane); }, reduced.matches ? 0 : 380);
}

/* 워커 */
const worker = new Worker(new URL('./brain.worker.js', import.meta.url), { type: 'module' });
worker.onmessage = ({ data }) => {
  if (data.type === 'progress') { loading = data.value; status(); }
  else if (data.type === 'ready') { ready = true; document.documentElement.dataset.ready = data.seconds.toFixed(2); document.documentElement.dataset.workers = data.count; status(); }
  else if (data.type === 'failed') { console.error(data.message); if (!ready) failed = true; status(); }
  else if (data.type === 'skipped') { pending.delete(data.id); scene?.skip(data.id); }
  else answer(data);
};
const cores = navigator.hardwareConcurrency || 4, small = (navigator.deviceMemory || 8) <= 4;
worker.postMessage({ op: 'start', sizes: SIZES, count: Math.max(1, Math.min(touch || small ? 3 : 6, cores - 2)) });

/* 저절로 하는 시연 */
let turn = 0;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function perform(sentence, by) {
  const mine = ++turn; demo = by; clear(); status(); const recorded = by === 'recorded';
  document.querySelectorAll('#samples button').forEach((b) => b.classList.toggle('on', b.textContent === sentence));
  if (recorded) {
    let word = null;
    for (const s of demoSteps) {
      await wait(s.key === ' ' ? 120 : 105 + Math.random() * 90); if (turn !== mine) return;
      const id = ++serial; scene?.press(id, s.key, s.key === ' ' ? '' : jamoOf(s.key));
      if (s.key === ' ') { word = { text: s.text, sep: ' ', raw: s.raw }; words.push(word); raw = shown = ''; } else { raw = s.raw; shown = s.text; sound.key(.4); }
      scene?.data(id, s); draw(); if (s.key === ' ') { settle(id, word, s); await wait(420); }
      if (turn !== mine) return;
    }
  } else for (const w of sentence.split(' ')) {
    for (const key of keysFor(w)) { await wait((by === 'sample' ? 62 : 88) + Math.random() * 70); if (turn !== mine) return; press(key); }
    await wait(110); if (turn !== mine) return; separate(' '); await wait(330); if (turn !== mine) return;
  }
  lastTouch = performance.now(); if (by === 'sample') demo = null; else demo = by === 'recorded' ? 'recorded' : 'idle-done'; status();
}
function takeOver() { // 치기 시작하면 바로 넘겨줍니다.
  lastTouch = performance.now(); if (demo) { turn++; demo = null; document.querySelectorAll('#samples .on').forEach((b) => b.classList.remove('on')); clear(); status(); }
}
setInterval(() => {
  if (document.hidden || !scene) return; const quiet = performance.now() - lastTouch;
  if (!ready) { if (demoSteps && quiet > (demo ? 1700 : words.length || raw ? (failed ? 2500 : 9000) : 500)) { lastTouch = Infinity; perform('안녕 hello', 'recorded'); } }
  else if (quiet > (demo ? 2600 : words.length || raw ? 9000 : 2500)) { lastTouch = Infinity; perform(SAMPLES[sampleAt++ % SAMPLES.length], 'idle'); }
}, 200);

/* 물리 글쇠: 한글 입력기가 켜져 있어도 자리(code)로 받습니다. */
const MARKS = { Period: ['.', '>'], Comma: [',', '<'], Slash: ['/', '?'], Digit1: ['1', '!'], Minus: ['-', '_'], Quote: ["'", '"'], Semicolon: [';', ':'] };
addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey) return; const c = e.code, onButton = e.target.closest?.('button, a');
  if (c === 'Tab' || (onButton && (c === 'Enter' || c === 'Space'))) return;
  let act;
  if (/^Key[A-Z]$/.test(c)) { const k = c[3], big = e.shiftKey !== e.getModifierState('CapsLock'); act = () => press(big ? k : k.toLowerCase()); }
  else if (c === 'Space' || c === 'Enter') act = () => separate(' ');
  else if (c === 'Backspace') act = back;
  else if (c === 'Escape') act = clear;
  else if (MARKS[c]) act = () => separate(MARKS[c][+e.shiftKey]);
  else if (/^Digit\d$/.test(c) && !e.shiftKey) act = () => separate(c[5]);
  if (!act) return; e.preventDefault(); takeOver(); act(); onButton?.blur?.();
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
  const b = e.target.closest('button'); if (!b) return; e.preventDefault(); takeOver(); const k = b.dataset.key; b.classList.add('down');
  if (k === '⇧') { shift = !shift; return keyboard(); }
  if (k === '⌫') { back(); clearTimeout(repeat); const again = () => { back(); lastTouch = performance.now(); repeat = setTimeout(again, 90); }; repeat = setTimeout(again, 420); return; }
  if (/[a-z]/.test(k)) { press(shift ? k.toUpperCase() : k); if (shift) { shift = false; keyboard(); } } else separate(k);
});
for (const n of ['pointerup', 'pointercancel']) addEventListener(n, () => { clearTimeout(repeat); document.querySelectorAll('.keys .down').forEach((b) => b.classList.remove('down')); });
$('keys').addEventListener('contextmenu', (e) => e.preventDefault());

$('samples').append(...SAMPLES.map((s) => { const b = document.createElement('button'); b.type = 'button'; b.textContent = s; b.onclick = () => { if (!ready) return void (s === SAMPLES[0] && demoSteps && (lastTouch = Infinity, perform(s, 'recorded'))); lastTouch = Infinity; perform(s, 'sample'); b.blur(); }; return b; }));
$('sound').onclick = (e) => { const on = sound.toggle(); $('sound').setAttribute('aria-pressed', on); $('sound').setAttribute('aria-label', on ? '소리 끄기' : '소리 켜기'); };

/* 캐릭터 */
const duo = document.querySelector('.duo'), eyes = duo.querySelectorAll('.eyes'); let gaze = 0;
function look() { gaze = -14; eyes.forEach((e) => { e.style.transform = `translate(${gaze}px, ${4 - Math.random() * 14}px)`; }); clearTimeout(look.t); look.t = setTimeout(() => eyes.forEach((e) => { e.style.transform = ''; }), 700); }
function hop(lane) { duo.classList.remove('k', 'e'); void duo.getBoundingClientRect(); duo.classList.add(lane === 'e' ? 'e' : 'k'); clearTimeout(hop.t); hop.t = setTimeout(() => duo.classList.remove('k', 'e'), 700); }
(function blink() { setTimeout(() => { eyes.forEach((e) => e.classList.add('blink')); setTimeout(() => eyes.forEach((e) => e.classList.remove('blink')), 110); blink(); }, 1800 + Math.random() * 3600); })();

/* 가리키면 한 줄 */
const canvas = $('stage'), tip = $('tip');
function hint(e) {
  if (!scene?.VP) return; const i = scene.pick(e.clientX, e.clientY); scene.pointer = [e.clientX / innerWidth * 2 - 1, e.clientY / innerHeight * 2 - 1];
  if (i < 0) { tip.hidden = true; return; } const s = STAGES[i]; tip.hidden = false; tip.firstChild.textContent = s.name; tip.lastChild.textContent = s.line;
  const w = tip.offsetWidth, h = tip.offsetHeight; tip.style.left = Math.max(12, Math.min(innerWidth - w - 12, e.clientX - w / 2)) + 'px'; tip.style.top = Math.max(76, e.clientY - h - 22) + 'px';
}
canvas.addEventListener('pointermove', (e) => { if (e.pointerType !== 'touch') hint(e); });
canvas.addEventListener('pointerdown', (e) => { hint(e); clearTimeout(hint.t); if (e.pointerType === 'touch') hint.t = setTimeout(() => { tip.hidden = true; }, 2600); });
canvas.addEventListener('pointerleave', () => { tip.hidden = true; if (scene) scene.pointer = [0, 0]; });

/* 시작 */
function resize() { const m = document.querySelector('main').getBoundingClientRect(); scene?.resize(innerWidth, innerHeight, { top: innerHeight < 560 ? 12 : touch ? 64 : 84, bottom: innerHeight - m.top + (touch ? 4 : 0), side: touch ? 8 : 24 }); draw(); }
async function recorded() {
  const buffer = await new Response((await fetch(new URL('../model/demo.bin.gz', import.meta.url))).body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer(), size = new Uint32Array(buffer, 0, 1)[0];
  const steps = JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 4, size))); for (const s of steps) for (const k of ['z', 'e', 'n', 'h', 'p']) s[k] = new Uint8Array(buffer, 4 + size + s[k][0], s[k][1]);
  return steps;
}
keyboard(); draw(); status();
document.fonts.load('700 46px "Hannyeong KR"', '한A').catch(() => {}).then(() => {
  try { scene = new Scene(canvas, { reduced: reduced.matches }); } catch (error) { console.error(error); $('status').textContent = '이 브라우저에서는 화면을 그릴 수 없어요.'; return; }
  resize(); scene.warm(); addEventListener('resize', resize); reduced.addEventListener('change', () => { scene.reduced = reduced.matches; });
  let last = performance.now(); const loop = (now) => { scene.frame((now - last) / 1000); last = now; requestAnimationFrame(loop); }; requestAnimationFrame(loop);
  document.documentElement.dataset.first = (performance.now() / 1000).toFixed(2);
  // 확인용. 화면에는 영향을 주지 않습니다.
  window.hannyeong = { scene, state: () => ({ text: words.map((w) => w.text + w.sep).join('') + (raw ? shown : ''), raw, demo, ready, pending: pending.size, fps: scene.fps, quality: scene.quality }) };
});
recorded().then((s) => { demoSteps = s; }, (error) => console.error(error));
