// Connects the scenes to the page: one renderer, one loop, only what is on screen gets drawn.
import { Renderer } from './gl.js';
import { clamp } from './math.js';
import * as scenes from './scenes.js';

const KINDS = { hero: scenes.Hero, flip: scenes.Flip, popup: scenes.Popup, context: scenes.Context, switch: scenes.Switch, laptop: scenes.Laptop, box: scenes.Box, pair: scenes.Pair, heart: scenes.Heart };
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
const pointer = { x: 0, y: 0, on: false };

class Toy {
  constructor(stage, canvas) {
    this.stage = stage; this.canvas = canvas; this.ctx = canvas.getContext('2d'); this.kind = canvas.dataset.toy; this.visible = false; this.lime = !!canvas.closest('.on-lime');
    this.scene = new KINDS[this.kind](this); this.button = canvas.closest('button');
    if (this.button) this.button.addEventListener('click', () => { this.scene.click(); this.onclick?.(); if (still && stage.gl) stage.settle(this); });
    if (this.kind === 'hero') this.grabbing();
  }
  measure() {
    const r = this.canvas.getBoundingClientRect(); if (!r.width) return false; const k = Math.min(devicePixelRatio || 1, 2) * (r.width * r.height > 1.6e6 ? .8 : 1);
    if (r.width !== this.w || r.height !== this.h || k !== this.k) { this.w = r.width; this.h = r.height; this.k = k; this.scene.resize(this.w, this.h); } this.rect = r; return true;
  }
  draw(dt, steps = 1) {
    if (!this.measure()) return; this.drawn = true; const r = this.rect, list = [];
    const env = { still, pointer: pointer.on, px: pointer.x - r.left, py: pointer.y - r.top, scroll: still ? .5 : clamp((innerHeight - r.top) / (innerHeight + r.height)) };
    env.nx = pointer.on ? clamp((env.px - r.width / 2) / innerWidth * 1.6, -1, 1) : 0; env.ny = pointer.on ? clamp((env.py - r.height / 2) / innerHeight * 1.6, -1, 1) : 0;
    let view; for (let i = 0; i < steps; i++) { list.length = 0; view = this.scene.update(dt, list, env); }
    const dark = this.stage.dark && !this.lime; view.rim = dark ? .5 : 0; if (dark) view.floor = 2.2;
    this.stage.gl.render(list, view, Math.round(this.w * this.k), Math.round(this.h * this.k), this.ctx);
  }
  grabbing() {
    const c = this.canvas, s = this.scene, at = (e) => { const r = c.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; }; let start = null;
    c.addEventListener('pointerdown', (e) => { if (still || !s.down(...at(e))) return; start = [e.clientX, e.clientY]; c.setPointerCapture(e.pointerId); c.classList.add('is-grabbing'); e.preventDefault(); });
    c.addEventListener('pointermove', (e) => { if (start) s.drag(...at(e)); else if (e.pointerType === 'mouse' && !still) c.classList.toggle('can-grab', s.over(...at(e))); });
    const end = (e) => { if (!start) return; s.up(e.type === 'pointerup' && Math.hypot(e.clientX - start[0], e.clientY - start[1]) < 6); start = null; c.classList.remove('is-grabbing'); };
    c.addEventListener('pointerup', end); c.addEventListener('pointercancel', end);
  }
}

export class ToyStage {
  constructor(canvases) {
    this.dark = false; this.toys = canvases.map((c) => new Toy(this, c));
    // Without WebGL2 the page still works: the objects are hidden and the text, demos and links stay.
    try { this.gl = new Renderer(); } catch (error) { console.error('3D 물체를 그릴 수 없습니다:', error); document.documentElement.classList.add('no-3d'); return; }
    const seen = new IntersectionObserver((es) => { for (const e of es) { const t = this.toys.find((x) => x.canvas === e.target); t.visible = e.isIntersecting; if (still && t.visible && !t.settled) this.settle(t); } }, { rootMargin: '80px' });
    for (const t of this.toys) seen.observe(t.canvas);
    addEventListener('pointermove', (e) => { pointer.on = e.pointerType === 'mouse'; pointer.x = e.clientX; pointer.y = e.clientY; }, { passive: true });
    document.documentElement.addEventListener('pointerleave', () => { pointer.on = false; });
    const faces = ['900 40px "Noto Sans KR"', '700 40px "JetBrains Mono"'], glyphs = '한영/늘오몇시야?meetinghelloAㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎㅏㅐㅑㅒㅓㅔㅕㅖㅗㅛㅜㅠㅡㅣ디space.pkgPR12';
    Promise.all(faces.map((f) => document.fonts.load(f, glyphs))).then(() => { this.gl.forgetTexts(); this.refresh(); }).catch((error) => console.error('키캡 글꼴 불러오기 실패:', error)).then(() => { if (!still) this.prepare(this.toys.slice()); });
    if (still) addEventListener('resize', () => this.refresh()); else { let last = performance.now(); const loop = (now) => { const dt = Math.min(.04, (now - last) / 1000); last = now; for (const t of this.toys) if (t.visible) t.draw(dt); requestAnimationFrame(loop); }; requestAnimationFrame(loop); }
  }
  get(kind) { return this.toys.find((t) => t.kind === kind); }
  setDark(dark) { this.dark = dark; this.refresh(); }
  // A toy's first frame builds its shapes, legends and canvas. Do that one toy at a time while the page is idle, not in the middle of a scroll.
  prepare(left) {
    const next = () => { const t = left.shift(); if (!t) return; if (!t.drawn) t.draw(1 / 60); idle(next); }, idle = (f) => (window.requestIdleCallback ? requestIdleCallback(f, { timeout: 1500 }) : setTimeout(f, 120));
    idle(next);
  }
  settle(t) { t.settled = true; t.draw(1 / 60, 260); }
  refresh() { if (still && this.gl) for (const t of this.toys) if (t.settled) t.draw(1 / 60); }
}
