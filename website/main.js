import { ToyStage } from './toys/toys.js';

// 한영키 이제는 안녕 → 한녕. 스크롤하면 가운데 글자가 빠지고 앞뒤가 붙습니다.
class HeroTitle {
  constructor(row, onMerge) {
    this.row = row; this.onMerge = onMerge; this.shown = 0; this.chars = Array.from(row.querySelectorAll('[data-char]')); this.second = row.querySelector('[data-title-second]');
    this.twoLines = window.matchMedia('(max-width: 760px)');
  }
  componentDidMount() {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const loop = () => {
      const target = Math.max(0, Math.min(1, (window.scrollY - 8) / 150));
      if (target !== this.shown) {
        this.shown += (target - this.shown) * 0.16;
        if (Math.abs(target - this.shown) < 0.0005) this.shown = target;
        this.render();
      }
      this.frame = requestAnimationFrame(loop);
    };
    this.frame = requestAnimationFrame(loop);
  }
  componentWillUnmount() { cancelAnimationFrame(this.frame); }
  render() {
    const p = this.shown * this.shown * (3 - 2 * this.shown), flight = Math.sin(Math.PI * p), last = this.chars.length - 1;
    this.chars.forEach((span, i) => {
      if (i === 0 || i === last) { span.style.transform = `translateY(${-flight * 0.08}em) rotate(${flight * (i ? 9 : -9)}deg)`; return; }
      span.style.maxWidth = ((1 - p) * (span.textContent === ' ' ? 0.3 : 1.1)) + 'em';
      span.style.opacity = Math.max(0, 1 - p * 1.5);
      span.style.transform = `translate(${flight * ((i % 3) - 1) * 0.3}em, ${flight * (0.9 + (i % 3) * 0.5)}em) rotate(${flight * ((i * 53) % 90 - 45)}deg)`;
    });
    const two = this.twoLines.matches;
    this.second.style.transform = two ? `translate(${p * this.chars[0].offsetWidth}px, ${-p * 1.06}em)` : '';
    const merged = this.shown > 0.97;
    if (merged && !this.merged) this.onMerge?.();
    this.merged = merged;
  }
}

class TypingDemo {
  // Every frame derives the whole demo from elapsed time, so keys ease in, committed words come into
  // focus and the caret blinks without relying on CSS keyframe animations.
  constructor(root, props = {}) {
    this.root = root;
    this.props = props;
    this.setState = (values) => { Object.assign(this.state, values); this.render(); };
    this.forceUpdate = () => this.render();
    const examples = [
      [['dhsmf', '오늘'], ['meeting', 'meeting'], ['auc', '몇'], ['tldi?', '시야?']],
      [['PR', 'PR'], ['dhffuTdj', '올렸어'], ['review', 'review'], ['qnxkrgo', '부탁해']],
      [['deploy', 'deploy'], ['Rmxskaus', '끝나면'], ['qkfh', '바로'], ['dkffuwnj', '알려줘']]
    ];
    // Per example: when each key goes down, when each word is committed with Space, and when it ends.
    this.timelines = examples.map((words) => {
      let t = 0;
      const plan = words.map(([keys, text], wi) => {
        const presses = [];
        for (let i = 0; i < keys.length; i++) {
          if (i > 0 || wi > 0) t += (i === 0 ? 150 : 92) + ((keys.charCodeAt(i) * 37) % 70);
          presses.push(t);
        }
        t += 260;
        const commit = t;
        t += 190;
        return { keys, text, presses, commit };
      });
      return { plan, length: plan[plan.length - 1].commit + 2600 };
    });
    this.total = this.timelines.reduce((sum, x) => sum + x.length, 0);
    this.state = { now: 0 };
  }
  componentDidMount() {
    const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (reduce) { this.still = true; this.forceUpdate(); return; }
    const started = performance.now();
    const loop = (now) => { this.setState({ now: now - started }); this.frame = requestAnimationFrame(loop); };
    this.frame = requestAnimationFrame(loop);
  }
  componentWillUnmount() { if (this.frame) cancelAnimationFrame(this.frame); }
  compose(keys) {
    const CHO = 'ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ', JUNG = 'ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ';
    const JONG = ['', 'ㄱ', 'ㄲ', 'ㄳ', 'ㄴ', 'ㄵ', 'ㄶ', 'ㄷ', 'ㄹ', 'ㄺ', 'ㄻ', 'ㄼ', 'ㄽ', 'ㄾ', 'ㄿ', 'ㅀ', 'ㅁ', 'ㅂ', 'ㅄ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ'];
    const MAP = { r:'ㄱ', R:'ㄲ', s:'ㄴ', e:'ㄷ', E:'ㄸ', f:'ㄹ', a:'ㅁ', q:'ㅂ', Q:'ㅃ', t:'ㅅ', T:'ㅆ', d:'ㅇ', w:'ㅈ', W:'ㅉ', c:'ㅊ', z:'ㅋ', x:'ㅌ', v:'ㅍ', g:'ㅎ',
      k:'ㅏ', o:'ㅐ', i:'ㅑ', O:'ㅒ', j:'ㅓ', p:'ㅔ', u:'ㅕ', P:'ㅖ', h:'ㅗ', y:'ㅛ', n:'ㅜ', b:'ㅠ', m:'ㅡ', l:'ㅣ' };
    const VV = { 'ㅗㅏ':'ㅘ', 'ㅗㅐ':'ㅙ', 'ㅗㅣ':'ㅚ', 'ㅜㅓ':'ㅝ', 'ㅜㅔ':'ㅞ', 'ㅜㅣ':'ㅟ', 'ㅡㅣ':'ㅢ' };
    const CC = { 'ㄱㅅ':'ㄳ', 'ㄴㅈ':'ㄵ', 'ㄴㅎ':'ㄶ', 'ㄹㄱ':'ㄺ', 'ㄹㅁ':'ㄻ', 'ㄹㅂ':'ㄼ', 'ㄹㅅ':'ㄽ', 'ㄹㅌ':'ㄾ', 'ㄹㅍ':'ㄿ', 'ㄹㅎ':'ㅀ', 'ㅂㅅ':'ㅄ' };
    const SPLIT = {}; for (const k in CC) SPLIT[CC[k]] = [k[0], k[1]];
    let out = '', cho = '', jung = '', jong = '';
    const flush = () => {
      if (cho && jung) out += String.fromCharCode(0xAC00 + (CHO.indexOf(cho) * 21 + JUNG.indexOf(jung)) * 28 + JONG.indexOf(jong));
      else out += cho + jung + jong;
      cho = jung = jong = '';
    };
    for (const ch of keys) {
      const j = MAP[ch] || MAP[ch.toLowerCase()];
      if (!j) { flush(); out += ch; continue; }
      if (CHO.includes(j)) {
        if (cho && jung && !jong && JONG.includes(j)) jong = j;
        else if (jong && CC[jong + j]) jong = CC[jong + j];
        else { flush(); cho = j; }
      } else {
        if (jong) {
          const [keep, move] = SPLIT[jong] || ['', jong];
          jong = keep; flush(); cho = move; jung = j;
        } else if (cho && !jung) jung = j;
        else if (jung && VV[jung + j]) jung = VV[jung + j];
        else { flush(); jung = j; }
      }
    }
    flush();
    return out;
  }

  renderVals() {
    const ease = (x) => 1 - Math.pow(1 - Math.max(0, Math.min(1, x)), 3);
    let clock = this.state.now % this.total, timeline = this.timelines[0];
    for (const candidate of this.timelines) {
      if (clock < candidate.length) { timeline = candidate; break; }
      clock -= candidate.length;
    }
    const plan = timeline.plan;
    if (this.still) clock = plan[plan.length - 1].commit + 1000;
    // The word on the keys row: the latest started word, kept (with its space key) until the next one starts.
    let current = -1;
    plan.forEach((word, i) => { if (word.presses[0] <= clock) current = i; });
    const active = current >= 0 ? plan[current] : null;
    const keys = [];
    if (active) {
      active.presses.forEach((at, i) => { if (at <= clock) keys.push({ label: active.keys[i] }); });
      if (active.commit <= clock) keys.push({ label: 'space' });
    }
    const words = plan.filter((word) => word.commit <= clock).map((word) => {
      const p = ease((clock - word.commit) / 380);
      return { text: word.text, className: this.compose(word.keys) === word.text ? '' : 'fixed', style: '--p: ' + p.toFixed(3) };
    });
    const typing = active && active.commit > clock ? active.keys.slice(0, active.presses.filter((at) => at <= clock).length) : '';
    let lastKey = -1e9;
    plan.forEach((word) => word.presses.concat(word.commit).forEach((at) => { if (at <= clock && at > lastKey) lastKey = at; }));
    const caretOn = this.still || clock - lastKey < 500 || Math.floor(this.state.now / 530) % 2 === 0;
    return {
      keys,
      words,
      raw: this.compose(typing),
      rawKeys: typing,
      caretOn
    };
  }
  render() {
    const values = this.renderVals();
    for (const name of ['words']) {
      const container = this.root.querySelector(`[data-${name}]`);
      while (container.children.length > values[name].length) container.lastElementChild.remove();
      values[name].forEach((item, i) => {
        const span = container.children[i] || container.appendChild(document.createElement('span'));
        span.textContent = item.label ?? item.text;
        span.style.cssText = item.style;
        span.className = item.className || '';
      });
    }
    this.root.querySelector('[data-raw]').textContent = values.raw;
    const caret = this.root.querySelector('[data-caret]');
    caret.style.opacity = values.caretOn ? 1 : 0;
    const count = values.keys.length;
    if (count > (this.count || 0)) this.props.onKey?.(values.keys[count - 1].label, caret, values.words[values.words.length - 1]);
    else if (count && count < this.count) this.props.onKey?.(values.keys[0].label, caret);
    this.count = count;
  }

}

class CompositionPreviewDemo extends TypingDemo {
  render() {
    const values = this.renderVals();
    const committed = values.words.map(word => word.text).join(' ');
    this.root.querySelectorAll('[data-preview-output]').forEach(output => {
      output.querySelector('[data-preview-committed]').textContent = committed + (committed && values.rawKeys ? ' ' : '');
      output.querySelector('[data-preview-composing]').textContent = output.dataset.previewOutput === 'ko' ? values.raw : values.rawKeys;
      output.querySelector('[data-preview-caret]').style.opacity = values.caretOn ? 1 : 0;
    });
  }
}

// 키를 누르는 시각은 설정 창의 시연과 같습니다: 누름 0.08초, 멈춤 0.12초, 두 번 누를 때 간격 0.1초, 2.5초마다 반복.
class Keycap {
  constructor(root, props = {}) {
    this.root = root; this.taps = Number(props.taps) === 2 ? 2 : 1; this.state = { depression: 0, shown: false };
    this.layers = ['before', 'after', 'wait', 'popup'].map((name) => [name, root.querySelector(`[data-${name}style]`)]).filter(([, layer]) => layer);
  }
  press() { this.started = performance.now() - 400; }
  componentDidMount() {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) { this.state = { depression: 0, shown: true }; this.render(); return; }
    const ease = (x) => 1 - (1 - x) * (1 - x);
    this.started = performance.now();
    const loop = (now) => {
      const elapsed = now - this.started - 450;
      let depression = 0, shown = false;
      if (elapsed >= 0) {
        const t = elapsed % 3200;
        for (let k = 0; k < this.taps; k++) {
          const s = t - k * 380;
          if (s >= 0 && s < 80) depression = 8 * ease(s / 80);
          else if (s >= 80 && s < 200) depression = 8;
          else if (s >= 200 && s < 280) depression = 8 * (1 - ease((s - 200) / 80));
        }
        shown = t >= this.taps * 380 - 300 && t < 2500;
      }
      const changed = shown !== this.state.shown;
      this.state = { depression, shown };
      if (changed) this.render();
      this.frame = requestAnimationFrame(loop);
    };
    this.frame = requestAnimationFrame(loop);
  }
  componentWillUnmount() { cancelAnimationFrame(this.frame); }
  render() { for (const [name, layer] of this.layers) layer.classList.toggle('is-on', (name === 'after' || name === 'popup') === this.state.shown); }
}

const stage = new ToyStage(Array.from(document.querySelectorAll('[data-toy]')));
const hero = stage.get('hero').scene;

const THEME_KEY = 'hannyeong.theme';
const themeToggle = document.querySelector('[data-theme-toggle]');
const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
const currentTheme = () => document.documentElement.dataset.theme || (systemDark.matches ? 'dark' : 'light');
const labelThemeToggle = () => {
  themeToggle.setAttribute('aria-label', currentTheme() === 'dark' ? '밝은 화면으로 바꾸기' : '어두운 화면으로 바꾸기');
};
themeToggle.addEventListener('click', () => {
  const next = currentTheme() === 'dark' ? 'light' : 'dark';
  document.documentElement.dataset.theme = next;
  try { localStorage.setItem(THEME_KEY, next); } catch (error) { /* 저장할 수 없으면 이번 방문에만 적용합니다. */ }
  labelThemeToggle();
  stage.setDark(next === 'dark');
});
systemDark.addEventListener('change', () => { labelThemeToggle(); stage.setDark(currentTheme() === 'dark'); });
labelThemeToggle();

stage.setDark(currentTheme() === 'dark');

const navLinks = Array.from(document.querySelectorAll('.nav-links a[href^="#"]'));
const navObserver = new IntersectionObserver((entries) => {
  for (const entry of entries) {
    if (!entry.isIntersecting) continue;
    for (const link of navLinks) {
      if (link.getAttribute('href') === `#${entry.target.id}`) link.setAttribute('aria-current', 'true');
      else link.removeAttribute('aria-current');
    }
  }
}, { rootMargin: '-45% 0px -50% 0px' });
for (const link of navLinks) {
  const target = document.querySelector(link.getAttribute('href'));
  if (target) navObserver.observe(target);
}

const introVideo = document.querySelector('[data-scroll-play]');
const introVideoObserver = new IntersectionObserver(([entry]) => {
  if (entry.isIntersecting && entry.intersectionRatio >= 0.25) {
    introVideo.play().catch(error => console.error('소개 영상 자동 재생 실패:', error));
  } else {
    introVideo.pause();
  }
}, { threshold: [0, 0.25] });
introVideoObserver.observe(introVideo);

const heroCanvas = stage.get('hero').canvas;
const keycaps = Array.from(document.querySelectorAll('[data-keycap]'), root => new Keycap(root, { taps: root.dataset.keycap }));
const demos = [
  new HeroTitle(document.querySelector('[data-hero-row]'), () => hero.hop()),
  new TypingDemo(document.querySelector('[data-typing]'), {
    onKey(label, caret, word) {
      if (!stage.get('hero').visible) return;
      const at = caret.getBoundingClientRect(), box = heroCanvas.getBoundingClientRect();
      hero.key(label, at.left - box.left, at.bottom - box.top);
      if (label === 'space') hero.hop(/[a-z]/i.test(word.text) ? 'N' : 'H', 11);
    }
  }),
  new CompositionPreviewDemo(document.querySelector('[data-composition-preview]')),
  ...keycaps
];
['flip', 'popup'].forEach((kind, i) => {
  const toy = stage.get(kind);
  Object.defineProperty(toy, 'signal', { get: () => keycaps[i].state });
  toy.onclick = () => keycaps[i].press();
});
// 3D 스위치를 누르면 아래 설정 예시의 공통 기본 표시가 함께 바뀝니다.
stage.get('switch').onchange = (language) => {
  const segments = document.querySelector('[data-common-segments]');
  document.querySelector('[data-common-output]').dataset.previewOutput = language;
  segments.setAttribute('aria-label', `공통 기본 표시: ${language === 'ko' ? '한글' : '영어'}`);
  Array.from(segments.children).forEach((segment, i) => segment.classList.toggle('selected', i === (language === 'ko' ? 0 : 1)));
};
for (const demo of demos) {
  demo.render();
  demo.componentDidMount();
}
const motionPreference = window.matchMedia('(prefers-reduced-motion: reduce)');
motionPreference.addEventListener('change', () => {
  for (const demo of demos) demo.componentWillUnmount();
  window.location.reload();
});

// 동의 창이 떠 있는 동안 첫 화면을 그만큼 줄여, 창이 다운로드 버튼을 가리지 않게 합니다.
const consentPanel = document.querySelector('[data-analytics-consent]');
new ResizeObserver(() => document.documentElement.style.setProperty('--consent', `${consentPanel.hidden ? 0 : consentPanel.offsetHeight}px`)).observe(consentPanel);
