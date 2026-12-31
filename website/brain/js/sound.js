// 무게 있는 글쇠 소리. 기본은 꺼짐. 외부 음원 없이 여기서 계산해 만듭니다.
// 글쇠 하나 = 짧은 접점 소리 + 바닥을 치는 낮은 울림 + 글쇠 몸통이 떨리는 여러 음 + 올라올 때의 작은 소리
const TAU = Math.PI * 2;
function dice(seed) { return () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 4294967296; }; }
function make(rate, seconds, seed, build) { // 낮은 음을 배음으로 두껍게 한 뒤 크기를 맞춥니다.
  const n = Math.ceil(seconds * rate), out = new Float32Array(n), random = dice(seed);
  const mode = (at, f, gain, fall) => { const p = random() * .4, o = Math.round(at * rate); for (let i = o; i < n; i++) { const t = (i - o) / rate; out[i] += Math.sin(TAU * f * t + p) * gain * Math.exp(-t * fall) * Math.min(1, t * 1400); } };
  const drop = (at, from, to, speed, gain, fall) => { let p = 0; const o = Math.round(at * rate); for (let i = o; i < n; i++) { const t = (i - o) / rate; p += (to + (from - to) * Math.exp(-t * speed)) / rate; out[i] += Math.sin(TAU * p) * gain * Math.exp(-t * fall) * Math.min(1, t * 900); } };
  const dust = (at, low, high, gain, fall) => { let a = 0, b = 0; const k = 1 - Math.exp(-TAU * high / rate), q = 1 - Math.exp(-TAU * low / rate), o = Math.round(at * rate); for (let i = o; i < n; i++) { const t = (i - o) / rate; a += k * (random() * 2 - 1 - a); b += q * (a - b); out[i] += (a - b) * gain * Math.exp(-t * fall) * Math.min(1, t * 4000); } };
  build({ mode, drop, dust, random });
  let top = 0; for (let i = 0; i < n; i++) { out[i] = Math.tanh(out[i] * 1.5); top = Math.max(top, Math.abs(out[i])); }
  const end = .012 * rate; for (let i = 0; i < n; i++) out[i] *= .89 / top * Math.min(1, (n - i) / end);
  return out;
}
const BODY = [[118, .5, 22], [186, .44, 30], [268, .42, 42], [418, .4, 58], [690, .3, 82], [1240, .2, 130], [2150, .1, 210]];
const press = (size, soft = 1) => ({ mode, drop, dust, random }) => {
  const k = size * (.94 + random() * .12), at = .003 + random() * .002; dust(0, 900, 4200, 1.3 * soft, 380); drop(at, 168 * k, 70 * k, 46, .95, 24 * k); dust(at, 160, 1500, 1.7 * soft, 78);
  for (const [f, g, d] of BODY) mode(at, f * k * (.97 + random() * .06), g * (.75 + random() * .5), d * k); const up = .092 + random() * .02; dust(up, 700, 3000, .13 * soft, 330); mode(up, 520 * k, .035, 90);
};
const slam = (ko) => ({ mode, drop, dust }) => { const k = ko ? 1 : 1.16; drop(0, 190 * k, 43 * k, 30, 1.25, 7); drop(.002, 240 * k, 86 * k, 34, .5, 10); dust(0, 120, 1800, 2.4, 46); dust(0, 900, 4200, 1.1, 300); for (const [f, g, d] of BODY) mode(.002, f * .72 * k, g * .8, d * .55); mode(.004, 73.4 * k, .32, 5.5); mode(.004, 110 * k, .24, 6.5); mode(.004, 146.8 * k, .13, 8); };
export const VOICES = { key: [10, .17, (i) => press(1)], space: [3, .22, (i) => press(.74)], erase: [3, .13, (i) => press(.88, .45)], ko: [1, .62, () => slam(true)], en: [1, .58, () => slam(false)] };

export class Sound {
  constructor() { this.on = false; this.live = []; this.last = -1; }
  toggle() {
    this.on = !this.on; if (this.on && !this.c) this.build(new AudioContext({ latencyHint: 'interactive' }));
    this.on ? this.c.resume() : this.c?.suspend(); return this.on;
  }
  build(c) {
    this.c = c; const all = this.all = {}; for (const [name, [count, seconds, build]] of Object.entries(VOICES)) all[name] = Array.from({ length: count }, (_, i) => { const d = make(c.sampleRate, seconds, 77 + i * 131 + name.charCodeAt(0) * 17, build(i)), b = c.createBuffer(1, d.length, c.sampleRate); b.copyToChannel(d, 0); return b; });
    // 여러 소리가 겹쳐도 찢어지지 않게: 눌러 주고(압축), 마지막에 둥글게 막습니다.
    const bus = this.bus = c.createGain(), press = c.createDynamicsCompressor(), soft = c.createWaveShaper(), out = c.createGain(); bus.gain.value = .8;
    for (const [k, v] of Object.entries({ threshold: -13, knee: 8, ratio: 5, attack: .004, release: .08 })) press[k].value = v;
    soft.curve = Float32Array.from({ length: 1025 }, (_, i) => { const x = i / 512 - 1; return Math.tanh(x * 1.15) / Math.tanh(1.15) * .92; }); soft.oversample = '2x'; out.gain.value = .7; bus.connect(press); press.connect(soft); soft.connect(out); out.connect(c.destination);
  }
  play(name, { gain = 1, pan = 0, speed = 1, at = 0, cut = 0 } = {}) {
    if (!this.on) return; const c = this.c, t = c.currentTime + at, set = this.all[name]; let i = Math.random() * set.length | 0; if (set.length > 1 && i === this.last) i = (i + 1) % set.length; this.last = i;
    const s = c.createBufferSource(), g = c.createGain(), p = c.createStereoPanner(); s.buffer = set[i]; s.playbackRate.value = speed * (.975 + Math.random() * .05); g.gain.value = gain; if (cut) g.gain.setTargetAtTime(0, t + cut, .014); p.pan.value = pan; s.connect(g); g.connect(p); p.connect(this.bus); s.start(t);
    const voice = { g, t }; this.live.push(voice); s.onended = () => { this.live = this.live.filter((v) => v !== voice); p.disconnect(); };
    if (this.live.length > 5) { const old = this.live.shift(); old.g.gain.setTargetAtTime(0, t, .008); } // 오래된 소리부터 부드럽게 물러납니다.
  }
  key(energy, x = 0) { this.play('key', { gain: (.72 + Math.random() * .16) * (1 - .22 * energy), pan: x * .3, cut: energy > .3 ? .078 - .04 * energy : 0 }); } // 빨리 칠수록 울림을 짧게 끊어 한 타 한 타가 들리게 합니다.
  space() { this.play('space', { gain: .8, cut: .11 }); }
  erase() { this.play('erase', { gain: .6 }); }
  word(korean) { this.play(korean ? 'ko' : 'en', { gain: 1 }); }
}
