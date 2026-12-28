// One small 3D scene per feature. Each scene fills a draw list; the Toy wrapper in toys.js handles canvas, pointer and visibility.
import { Mat, Spring, clamp, lerp, smooth, bump } from './math.js';
import { keycap, slab, heart } from './shapes.js';
import { Char, Wobble } from './characters.js';
import { World, Body, capCircles } from './physics.js';
import { LOOK, PAPER } from './gl.js';

const cache = new Map(), once = (k, f) => { if (!cache.has(k)) cache.set(k, f()); return cache.get(k); };
const orbit = (at, dist, az, el) => [at[0] + Math.sin(az) * Math.cos(el) * dist, at[1] + Math.sin(el) * dist, at[2] + Math.cos(az) * Math.cos(el) * dist];
const MONO = '"JetBrains Mono", Menlo, monospace', SYS = '-apple-system, "SF Pro Text", system-ui, sans-serif';
const COMMAND = (w, h) => ({ axis: 1, w, h, lines: [['⌘', .46, .5, .4, '500', SYS], ['command', .135, .5, .74, '700', SYS]] });
const FRONT = [-.55, 1, .85];

/* ---------- hero: a pile you can throw around ---------- */
const JAMO = { r: 'ㄱ', R: 'ㄲ', s: 'ㄴ', e: 'ㄷ', E: 'ㄸ', f: 'ㄹ', a: 'ㅁ', q: 'ㅂ', Q: 'ㅃ', t: 'ㅅ', T: 'ㅆ', d: 'ㅇ', w: 'ㅈ', W: 'ㅉ', c: 'ㅊ', z: 'ㅋ', x: 'ㅌ', v: 'ㅍ', g: 'ㅎ', k: 'ㅏ', o: 'ㅐ', i: 'ㅑ', O: 'ㅒ', j: 'ㅓ', p: 'ㅔ', u: 'ㅕ', P: 'ㅖ', h: 'ㅗ', y: 'ㅛ', n: 'ㅜ', b: 'ㅠ', m: 'ㅡ', l: 'ㅣ' };
const HB = [[0, 2.36, 2.3], ...[-1.1, -.5, .2, .9, 1.45].map((x) => [x, 5.05, .47]), ...[-.6, 0, .5, 1].map((x) => [x, 6.15, .45])];
const NB = [...[1.3, 2.2, 3.1, 4.04].map((y) => [-.98, y, 1.22]), [-.2, 1.05, 1.05], [.5, 1.05, 1.05], [1.17, 1.05, 1.05]];

export class Hero {
  constructor(toy) {
    this.toy = toy; this.world = new World(10); this.n = 0; this.t = 0; this.chars = [];
    for (const [kind, circles, mid] of [['H', HB, 2.4], ['N', NB, 1.7]]) {
      const b = new Body(circles.map(([x, y, r]) => [x, y - mid, r]), 16, 70, 0, 9, { upright: 90, home: 0, kind, mid });
      b.place(); this.world.bodies.push(b); this.chars.push({ b, char: new Char(kind), w: new Wobble(kind === 'H' ? 0 : 1.7), yaw: 0 });
    }
  }
  resize(w, h) {
    this.ppu = clamp(w * .021 + 21, 27, 52); this.strip = parseFloat(getComputedStyle(this.toy.canvas).getPropertyValue('--floor')) || 120;
    const half = this.world.half = w / this.ppu / 2, gap = clamp(half * .47, 2.75, 6.8); this.size = w < 700 ? 1.7 : 1.9; this.max = w < 700 ? 9 : Math.round(clamp(w / 110, 9, 14));
    this.chars[0].b.home = -gap; this.chars[1].b.home = gap + .3; if (!this.ready) { this.ready = true; this.chars[0].b.x = -gap; this.chars[1].b.x = gap + .3; this.chars[1].b.y = 13; this.chars[0].b.y = 11; this.seed(); }
    const H = h / this.ppu; this.top = H - this.strip / this.ppu; this.fov = .3; this.dist = H / 2 / Math.tan(this.fov / 2); this.at = [0, H / 2 - this.strip / this.ppu, 0]; this.el = .1;
  }
  seed() { const L = [['한/영', 'white'], ['한/영', 'lime'], ['한/영', 'ink'], ['한/영', 'white'], ['한/영', 'lime'], ['한/영', 'ink'], ['한/영', 'white']], h = this.world.half; L.slice(0, h < 8 ? 5 : 7).forEach(([s, c], i, a) => this.drop([[s, .36, .5, .5]], c, lerp(-h * .8, h * .8, (i + .5) / a.length), 13 + (i * 5) % 7)); }
  key(label, x, bottom) { // one keycap per typed key, in the promo film's "d ㅇ" style
    if (!this.ready) return;
    const wx = x === undefined ? 0 : (x - this.toy.w / 2) / this.ppu, y = bottom === undefined ? this.top * .7 : (this.toy.h - this.strip - bottom) / this.ppu - 1.3;
    if (label === 'space') return this.drop([['space', .27, .5, .5, '700', MONO]], 'lime', wx, y, 2.1);
    this.drop(JAMO[label] ? [[label, .44, .33, .5, '700', MONO], [JAMO[label], .38, .7, .5]] : [[label, .5, .5, .5, '700', MONO]], 'white', wx, y);
  }
  drop(lines, color, x, y, wide = 1) {
    const s = this.size, w = s * wide, r = (k) => (Math.sin((this.n + 1) * k) * 43758.5) % 1, lim = this.world.half - w; this.n++;
    const b = new Body(capCircles(w, s), .9 * wide, .55 * wide * (1 + wide * wide) / 2, clamp(x + (this.n % 2 ? 1 : -1) * s * .55 + r(12.9) * .5, -lim, lim), y, { box: true, lines, color, wide, vx: r(7.7) * 5, vy: -13, w: r(3.3) * 5, tilt: [r(5.1) * .3, r(9.2) * .34], tum: new Spring(1, 26, 7) });
    b.a = r(4.4) * .7; b.tum.to = 0; b.spin = [r(2.2) * 5, r(8.1) * 5]; b.grow = new Spring(.2, 300, 22); b.grow.to = 1; b.place(); this.world.bodies.push(b);
    const caps = this.world.bodies.filter((q) => q.box && !q.dying); if (caps.length > this.max) caps[0].dying = true;
  }
  hop(kind, v = 15) { for (const c of this.chars) if ((!kind || c.b.kind === kind) && c.b.touch) { c.b.vy = v * (this.world.half < 8 ? .6 : 1); c.w.kick(-2); } }
  point(px, py) { return [(px - this.toy.w / 2) / this.ppu, (this.toy.h - this.strip - py) / this.ppu]; }
  down(px, py) { const [x, y] = this.point(px, py), b = this.world.at(x, y); if (!b) return false; const c = Math.cos(b.a), s = Math.sin(b.a), dx = x - b.x, dy = y - b.y; this.world.grab = { b, lx: dx * c + dy * s, ly: -dx * s + dy * c, x, y }; return true; }
  drag(px, py) { const g = this.world.grab; if (g) { [g.x, g.y] = this.point(px, py); g.y = Math.max(g.y, .3); } }
  up(tap) { const g = this.world.grab; this.world.grab = null; if (g && tap) { g.b.vy += g.b.upright ? 17 : 14; g.b.w += g.b.upright ? 0 : (Math.random() - .5) * 14; } }
  over(px, py) { const [x, y] = this.point(px, py); return !!this.world.at(x, y); }
  update(dt, list, env) {
    this.t += dt; const W = this.world; W.step(dt);
    for (const b of W.bodies) if (b.box) { b.tum.step(dt); if (b.dying) { b.grow.to = -.05; } b.grow.step(dt); } W.bodies = W.bodies.filter((b) => !(b.dying && b.grow.x < .06));
    const s = this.size;
    for (const b of W.bodies) if (b.box) {
      const w = b.wide > 1 ? once(`wide${s}`, () => keycap(s * 2.1, s, 1.15, { taper: .15, r: .36, bev: .2, dish: .07 })) : once(`cap${s}`, () => keycap(s, s, 1.15, { taper: .15, r: .36, bev: .2, dish: .07 }));
      const m = new Mat().t(b.x, b.y, 0).rz(b.a).rx(b.tilt[0] + b.tum.x * b.spin[0]).ry(b.tilt[1] + b.tum.x * b.spin[1]).s(Math.max(.01, b.grow.x)).rx(Math.PI / 2).t(0, -.55, 0);
      list.push({ mesh: w, m, mat: LOOK[b.color], ink: b.color === 'ink' ? PAPER : undefined, text: { axis: 1, w: (b.wide > 1 ? 1.75 : 1) * s * .78, h: s * .78, lines: b.lines } });
    }
    const [mx, my] = this.point(env.px, env.py);
    for (const c of this.chars) {
      const b = c.b; if (b.hit) { c.w.kick(clamp(b.hit * .28, 0, 5)); b.hit = 0; } c.w.step(dt, b.ax, b.ay);
      const dx = mx - b.x, dy = my - b.y - 1, d = Math.hypot(dx, dy) + 4, look = env.pointer ? [dx / d * .42, dy / d * .34] : [-Math.sign(b.x) * .1 + .12 * Math.sin(this.t * .7), .12 * Math.sin(this.t * .9)];
      c.yaw += ((env.pointer ? dx / d * .5 : -Math.sign(b.x) * .12) - c.yaw) * (1 - Math.exp(-dt * 6));
      c.char.draw(list, new Mat().t(b.x, b.y - b.mid, 0), { ...c.w.pose(look, dt), roll: b.a, yaw: c.yaw, pitch: env.pointer ? -dy / d * .12 : 0 }, LOOK);
    }
    return { fov: this.fov, eye: orbit(this.at, this.dist, 0, this.el), at: this.at, focus: [0, 3, 0], span: Math.max(10, this.world.half * 1.08), key: FRONT, floor: 1, fade: this.world.half * 1.5 };
  }
}

/* ---------- shared stage for single objects ---------- */
class Prop {
  constructor(toy) { this.toy = toy; this.t = 0; this.ry = new Spring(0, 60, 10); this.rx = new Spring(0, 60, 10); this.pop = new Spring(0, 260, 12); this.on = false; }
  resize(w, h) { this.aspect = w / h; }
  click() { this.pop.v += 5; }
  // Turn with the page, lean towards the pointer.
  turn(dt, env, amount = .5, reach = .5) { this.t += dt; this.ry.to = (env.scroll - .5) * -2 * amount + env.nx * reach; this.rx.to = env.ny * reach * .4; this.ry.step(dt); this.rx.step(dt); this.pop.step(dt); return new Mat().ry(this.ry.x).rx(this.rx.x); }
  view(at, dist, az, el, span, o = {}) { const d = dist / Math.min(1, this.aspect * (o.fit || 1)), half = d * Math.tan(.18) * this.aspect; return { fov: .36, eye: orbit(at, d, az, el), at, focus: [at[0], 0, at[2]], span, key: FRONT, floor: 1, fade: Math.min(half * .97, span * 1.4), ...o }; }
}

export class Flip extends Prop { // one lime command key
  update(dt, list, env) {
    const m = this.turn(dt, env, .35, .4).ry(-.42), p = (this.toy.signal?.depression || 0) / 8, press = p * 1.25 + this.pop.x * .3;
    list.push({ mesh: once('plate', () => slab(11.4, 11.4, 1.1, 2.2, .35)), m: m.clone().t(0, .55, 0).rx(-Math.PI / 2), mat: LOOK.ink });
    list.push({ mesh: once('bigcap', () => keycap(9.6, 9.6, 5, { taper: 1, r: 1.7, bev: .7, dish: .28, seg: 14 })), m: m.clone().t(0, 1.5 - press, 0), mat: LOOK.lime, text: COMMAND(6, 6) });
    return this.view([0, 2.6, 0], 43, 0, .62, 11);
  }
}
export class Popup extends Prop { // two taps, two candidates spring out
  constructor(toy) { super(toy); this.a = new Spring(0, 190, 13); this.b = new Spring(0, 150, 13); }
  update(dt, list, env) {
    const m = this.turn(dt, env, .3, .4).ry(.36), s = this.toy.signal || {}, press = (s.depression || 0) / 8 * 1 + this.pop.x * .3; this.a.to = this.b.to = s.shown ? 1 : 0; this.a.step(dt); this.b.step(dt);
    list.push({ mesh: once('plateS', () => slab(9.4, 9.4, 1, 1.9, .32)), m: m.clone().t(0, .5, 0).rx(-Math.PI / 2), mat: LOOK.lime });
    list.push({ mesh: once('midcap', () => keycap(7.8, 7.8, 3.8, { taper: .8, r: 1.4, bev: .55, dish: .22, seg: 14 })), m: m.clone().t(0, 1.3 - press, 0), mat: LOOK.white, text: COMMAND(5, 5) });
    const card = once('card', () => slab(8.6, 2.3, .9, .7, .26));
    [[this.b, 9.9, 'lime', [['1', .3, .1, .53, '700', MONO], ['hello', .56, .5, .5]]], [this.a, 7.1, 'ink', [['2', .3, .1, .53, '700', MONO], ['ㅗ디ㅣㅐ', .5, .53, .5]]]].forEach(([k, y, c, lines], i) => { if (k.x < .03) return; list.push({ mesh: card, m: m.clone().t(0, lerp(3.4, y, k.x) + .12 * Math.sin(this.t * 2 + i), i ? .5 : 1).rx(-.1).rz((1 - k.x) * .5).s(Math.max(.02, k.x)), mat: LOOK[c], ink: c === 'ink' ? PAPER : undefined, text: { axis: 2, w: 8, h: 2, lines } }); });
    return this.view([0, 5, 0], 45, 0, .42, 11);
  }
}
export class Context extends Prop { // a word train; ㅎ reads what comes before and after
  constructor(toy) { super(toy); this.char = new Char('H'); this.w = new Wobble(.6); this.y = 0; this.v = 0; }
  click() { this.v = 13; this.w.kick(-2); }
  update(dt, list, env) {
    const m = this.turn(dt, env, .22, .16).ry(-.12), words = [['오늘', 5.4, 'white'], ['meeting', 9.4, 'lime'], ['몇', 3.6, 'white'], ['시야?', 6.4, 'white']], open = 1 - smooth(env.scroll * 2.6 - .25), gap = .7 + open * 1.6, total = words.reduce((a, b) => a + b[1], 0) + gap * 3; let x = -total / 2;
    words.forEach(([s, w, c], i) => {
      const cx = x + w / 2, y = 1.95 + Math.max(0, Math.sin(this.t * 2.2 - i * .7)) ** 6 * .22;
      list.push({ mesh: once(`word${w}`, () => slab(w, 3.8, 3.6, 1, .42)), m: m.clone().t(cx, y, 0), mat: LOOK[c], text: { axis: 2, w: w * .92, h: 3.4, lines: [[s, s === 'meeting' ? .56 : .6, .5, .5]] } });
      if (i < 3) list.push({ mesh: once('rod', () => slab(3.4, .9, .9, .42, .3)), m: m.clone().t(x + w + gap / 2, 1.5, 0), mat: LOOK.ink }); x += w + gap;
    });
    const ox = -total / 2 + 5.4 + gap + 4.7, vy = this.v; if (this.y > 0 || this.v > 0) { this.v -= 36 * dt; this.y += this.v * dt; if (this.y < 0) { this.w.kick(clamp(-this.v * .3, 0, 4)); this.y = this.v = 0; } } this.w.step(dt, 0, (this.v - vy) / Math.max(dt, .004));
    const side = Math.sin(this.t * .9) > 0 ? 1 : -1; this.char.draw(list, m.clone().t(ox, 3.8 + this.y, 0), { ...this.w.pose([side * .3, -.3], dt), s: .92, yaw: side * .28 }, LOOK);
    return this.view([0, 4.7, 0], 34, 0, .2, 19, { fit: .43 });
  }
}
export class Switch extends Prop { // pick what shows while typing
  constructor(toy) { super(toy); this.x = new Spring(-1, 210, 17); }
  click() { this.on = !this.on; this.x.to = this.on ? 1 : -1; this.toy.emit(this.on ? 'en' : 'ko'); }
  update(dt, list, env) {
    this.x.step(dt); const m = new Mat().t(0, 4.6 + .16 * Math.sin(this.t * 1.7), 0).mul(this.turn(dt, env, .3, .5)).ry(.38).rx(-.34).rz(-this.x.x * .05), x = this.x.x * 3.35;
    list.push({ mesh: once('sbase', () => slab(14.6, 7.9, 2.6, 3.9, .8, 14)), m, mat: LOOK.ink });
    list.push({ mesh: once('strack', () => slab(13, 6.3, .5, 3.1, .2, 14)), m: m.clone().t(0, 0, 1.3), mat: LOOK.screen, ink: [.42, .42, .42], text: { axis: 2, w: 13, h: 6.3, lines: [['한', .42, .243, .5], ['A', .46, .757, .5]] } });
    list.push({ mesh: once('sknob', () => slab(5.9, 5.9, 3, 2.94, .75, 14)), m: m.clone().t(x, 0, 2.7).rz(-this.x.v * .02), mat: this.x.x > 0 ? LOOK.white : LOOK.lime, text: { axis: 2, w: 4.6, h: 4.6, lines: [[this.x.x > 0 ? 'A' : '한', .72, .5, .52]] } });
    return this.view([0, 4.5, 0], 45, 0, .16, 12);
  }
}
export class Coin extends Prop { // the other language is on the other side
  constructor(toy) { super(toy); this.f = new Spring(0, 34, 6); }
  click() { this.f.to += Math.PI; this.f.v += 6; }
  update(dt, list, env) {
    this.f.step(dt); this.turn(dt, env, 0, .4); const spin = this.f.x + smooth(env.scroll * 1.9 - .45) * Math.PI * 2 + Math.max(0, Math.sin(this.t * .5)) ** 8 * .5, m = new Mat().t(0, 4.95 + Math.abs(Math.sin(this.f.x)) * 1.4, 0).rx(this.rx.x - .05).ry(spin + this.ry.x - .5), half = once('coin', () => slab(9.4, 9.4, 1.15, 4.69, .36, 18)), rim = once('coinrim', () => slab(7.7, 7.7, .5, 3.84, .16, 18));
    [[0, 'lime', 'white', '한'], [Math.PI, 'ink', 'ink', 'A']].forEach(([a, c, , s]) => { const q = m.clone().ry(a); list.push({ mesh: half, m: q.clone().t(0, 0, .56), mat: LOOK[c] }); list.push({ mesh: rim, m: q.clone().t(0, 0, 1.08), mat: LOOK[c], ink: c === 'ink' ? PAPER : undefined, text: { axis: 2, w: 6.4, h: 6.4, lines: [[s, .8, .5, .53]] } }); });
    return this.view([0, 4.6, 0], 42, 0, .16, 11);
  }
}
export class Laptop extends Prop { // ㅎ stays inside this Mac
  constructor(toy) { super(toy); this.char = new Char('H'); this.w = new Wobble(1); this.y = this.v = 0; this.lid = new Spring(1.9, 90, 9); }
  click() { this.v = 14; this.lid.v -= 3; }
  update(dt, list, env) {
    const m = this.turn(dt, env, .35, .4).ry(-.34); this.lid.to = 1.72 + .28 * smooth(env.scroll * 1.6); this.lid.step(dt); const v0 = this.v; if (this.y > 0 || this.v > 0) { this.v -= 36 * dt; this.y += this.v * dt; if (this.y < 0) { this.w.kick(clamp(-this.v * .3, 0, 4)); this.lid.v += 1.2; this.y = this.v = 0; } } this.w.step(dt, 0, (this.v - v0) / Math.max(dt, .004));
    const W = 15, D = 10.4; list.push({ mesh: once('deck', () => slab(W, D, .85, 1.1, .3)), m: m.clone().t(0, .45, 0).rx(-Math.PI / 2), mat: LOOK.white }, { mesh: once('keys', () => slab(12.8, 4.7, .16, .4, .07)), m: m.clone().t(0, .9, -1.7).rx(-Math.PI / 2), mat: LOOK.screen }, { mesh: once('pad', () => slab(4.6, 2.9, .1, .4, .04)), m: m.clone().t(0, .89, 3).rx(-Math.PI / 2), mat: LOOK.white });
    const cap = once('tiny', () => slab(.86, .74, .2, .17, .07, 3)); for (let r = 0; r < 4; r++) for (let c = 0; c < 12; c++) { if (r === 3 && c > 3 && c < 8) continue; list.push({ mesh: cap, m: m.clone().t(-5.75 + c * 1.045, 1.03, -3.25 + r * 1.03).rx(-Math.PI / 2), mat: LOOK.ink, shadow: false }); }
    list.push({ mesh: once('spacebar', () => slab(4, .74, .2, .17, .07, 3)), m: m.clone().t(0, 1.03, -.16).rx(-Math.PI / 2), mat: LOOK.ink, shadow: false });
    const lid = m.clone().t(0, .75, -D / 2 + .25).rx(Math.PI / 2 - this.lid.x); list.push({ mesh: once('lid', () => slab(W, 9.8, .5, 1.1, .2)), m: lid.clone().t(0, 4.9, 0), mat: LOOK.white }, { mesh: once('glass', () => slab(14.2, 9, .3, .75, .06)), m: lid.clone().t(0, 4.95, .2), mat: LOOK.screen });
    this.char.draw(list, m.clone().t(0, 1.1 + this.y, .9), { ...this.w.pose([env.nx * .4, env.ny * -.25], dt), s: .98, yaw: .26 + env.nx * .3 }, LOOK);
    return this.view([0, 4.6, 0], 57, 0, .3, 14);
  }
}
export class Box extends Prop { // the package; ㄴ pops out
  constructor(toy) { super(toy); this.char = new Char('N'); this.w = new Wobble(.3); this.o = new Spring(0, 70, 8); this.r = new Spring(-6, 120, 9); }
  click() { this.r.v += 22; this.o.v += 5; }
  update(dt, list, env) {
    const m = this.turn(dt, env, .4, .4).ry(.56), open = env.scroll > .3 ? 1 : 0; this.o.to = open; this.o.step(dt); this.r.to = this.o.x > .5 ? 1.5 : -6; const v0 = this.r.v; this.r.step(dt); this.w.step(dt, 0, (this.r.v - v0) / Math.max(dt, .004));
    const S = 9.4, H = 6.6, T = .5, wall = once('wall', () => slab(S, H, T, .3, .16)); 
    list.push({ mesh: once('floor', () => slab(S, S, T, .3, .16)), m: m.clone().t(0, T / 2, 0).rx(-Math.PI / 2), mat: LOOK.lime });
    for (let i = 0; i < 4; i++) {
      const q = m.clone().ry(i * Math.PI / 2).t(0, H / 2, S / 2 - T / 2); list.push({ mesh: wall, m: q, mat: LOOK.lime, text: i % 2 ? undefined : { axis: 2, w: 7.6, h: 4, lines: [['.pkg', .62, .5, .5, '700', MONO]] } });
      const a = lerp(-1.5, .95 + (i % 2) * .3, this.o.x), f = q.clone().t(0, H / 2 - .12, 0).rx(a); list.push({ mesh: once('flap', () => slab(S - .5, 4.3, .4, .3, .14)), m: f.t(0, 2.2 , 0), mat: i % 2 ? LOOK.lime : LOOK.ink });
    }
    if (this.r.x > -5.5) this.char.draw(list, m.clone().t(.2, this.r.x + .4, 0).ry(-.56), { ...this.w.pose([env.nx * .3, env.ny * -.25], dt), s: 1.32, yaw: env.nx * .4 - .15 }, LOOK);
    return this.view([0, 5.4, 0], 60, 0, .4, 14);
  }
}
export class Pair extends Prop {
  constructor(toy) { super(toy); this.c = ['H', 'N'].map((k, i) => ({ char: new Char(k), w: new Wobble(i * 1.4), y: 0, v: 0, x: i ? 2.35 : -2.3 })); this.next = 1; this.i = 0; }
  hop(i, v = 13) { const c = this.c[i]; if (c.y === 0) { c.v = v; c.w.kick(-2); } }
  click() { this.hop(0, 16); setTimeout(() => this.hop(1, 16), 130); }
  update(dt, list, env) {
    const m = this.turn(dt, env, .35, .3); if (this.t > this.next && !env.still) { this.next = this.t + 1.5; this.hop(this.i++ % 2, 9.5); }
    this.c.forEach((c, i) => { const v0 = c.v; if (c.y > 0 || c.v > 0) { c.v -= 36 * dt; c.y += c.v * dt; if (c.y < 0) { c.w.kick(clamp(-c.v * .3, 0, 4)); c.y = c.v = 0; } } c.w.step(dt, 0, (c.v - v0) / Math.max(dt, .004)); c.char.draw(list, m.clone().t(c.x, c.y, 0), { ...c.w.pose([(i ? -.2 : .2) + env.nx * .3, env.ny * -.25], dt), yaw: env.nx * .4 }, LOOK); });
    return this.view([0, 3.5, 0], 31, 0, .16, 9);
  }
}
export class Heart extends Prop {
  click() { this.pop.v += 9; }
  update(dt, list, env) {
    const b = this.t * 1.1 % 1, beat = env.still ? 0 : .05 * bump(b, 0, .16) + .035 * bump(b, .2, .36), s = 7.4 * (1 + beat + this.pop.x * .16), m = new Mat().t(0, 1.6 + .15 * Math.sin(this.t * 1.5), 0).mul(this.turn(dt, env, .6, .6)).ry(.3).t(0, 4, 0).s(s).t(0, -.52, 0);
    list.push({ mesh: once('heart', heart), m, mat: LOOK.lime });
    return this.view([0, 4.4, 0], 38, 0, .14, 11);
  }
}
