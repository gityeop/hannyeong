// 짧은 소리. 기본은 꺼짐. 파일 없이 바로 만듭니다.
const NOTES = [0, 3, 5, 7, 10, 12, 15, 17, 19, 22];
export class Sound {
  constructor() { this.on = false; this.step = 0; }
  toggle() {
    this.on = !this.on;
    if (this.on && !this.c) {
      const c = this.c = new AudioContext(), out = this.out = c.createGain(), limit = c.createDynamicsCompressor(), echo = c.createDelay(1), back = c.createGain(), dark = c.createBiquadFilter();
      out.gain.value = .5; echo.delayTime.value = .19; back.gain.value = .32; dark.type = 'lowpass'; dark.frequency.value = 2400;
      out.connect(limit); out.connect(echo); echo.connect(dark); dark.connect(back); back.connect(echo); dark.connect(limit); limit.connect(c.destination);
    }
    this.on ? this.c.resume() : this.c?.suspend();
    return this.on;
  }
  tone(freq, { at = 0, long = .2, gain = .2, type = 'triangle', to }) {
    const c = this.c, t = c.currentTime + at, o = c.createOscillator(), g = c.createGain(); o.type = type; o.frequency.setValueAtTime(freq, t); if (to) o.frequency.exponentialRampToValueAtTime(to, t + long);
    g.gain.setValueAtTime(0, t); g.gain.linearRampToValueAtTime(gain, t + .004); g.gain.exponentialRampToValueAtTime(.0008, t + long); o.connect(g); g.connect(this.out); o.start(t); o.stop(t + long + .02);
  }
  key(energy) { if (!this.on) return; const n = NOTES[this.step++ % NOTES.length]; this.tone(130, { long: .05, gain: .16, type: 'square', to: 60 }); this.tone(330 * 2 ** (n / 12), { at: .01, long: .16 + energy * .1, gain: .1 }); }
  word(korean) { if (!this.on) return; this.step = 0; (korean ? [0, 7, 12, 16] : [0, 5, 12, 17]).forEach((n, i) => this.tone((korean ? 392 : 440) * 2 ** (n / 12), { at: i * .035, long: .7, gain: .13, type: 'sine' })); this.tone(90, { long: .35, gain: .4, type: 'sine', to: 42 }); }
}
