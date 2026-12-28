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

// 입력 중 자동 판별이 켜진 0.4.36에서 글자를 하나 칠 때마다 화면에 남는 글자를 그대로 옮겼습니다.
// [친 키, 키마다 보이는 글자]. 물음표처럼 단어를 마치는 기호는 앞 단어에 붙어 있습니다.
const HERO_EXAMPLES = [
  [['dhsmf', 'ㅇ 오 온 오느 오늘'], ['meeting', 'm me mee meet meeti meetin meeting'], ['auc', 'a 며 몇'], ['tldi?', 't 시 싱 시야 시야?']],
  [['PR', 'P PR'], ['dhffuTdj', 'd 오 올 dhff 올려 올렸 올렸ㅇ 올렸어'], ['review', 'ㄱ ㄱㄷ rev revi revie review'], ['qnxkrgo', 'q 부 붙 부타 부탁 부탁ㅎ 부탁해']],
  [['deploy', 'ㅇ ㅇㄷ dep depl deplo deploy'], ['Rmxskaus', 'R 끄 끝 끝ㄴ 끝나 끝남 끝나며 끝나면'], ['qkfh', 'q 바 발 바로'], ['dkffuwnj', 'd 아 알 알ㄹ 알려 알렺 알려주 알려줘']]
];
const LIVE_EXAMPLES = [
  [['dhsmf', 'ㅇ 오 온 오느 오늘'], ['design', 'ㅇ ㅇㄷ des desi desig design'], ['qhkwnj', 'q 보 봐 봦 봐주 봐줘']],
  [['github', 'ㅎ gi git gith githu github'], ['fldzm', 'f 리 링 링ㅋ 링크'], ['qhsownj', 'q 보 본 보내 보냊 보내주 보내줘']],
  [['sodlf', 's 내 냉 내이 내일'], ['release', 'ㄱ ㄱㄷ rel rele relea releas release'], ['gkwk', 'g 하 핮 하자']]
];
const isEnglish = (text) => /^[a-z]+$/i.test(text);

class TypingDemo {
  // Every frame derives the whole demo from elapsed time, so the highlight and the caret follow the clock
  // without CSS keyframe animations. props: examples, pace (1 = quick typing), onKey(label, caret, word).
  constructor(root, props) {
    this.root = root; this.props = props; this.now = 0; this.language = 'ko';
    this.caret = root.querySelector('[data-caret]'); this.lists = ['words', 'keys'].map((name) => [name, root.querySelector(`[data-${name}]`)]).filter(([, list]) => list);
    // Per example: when each key goes down, when each word is finished with Space, and when it ends.
    this.timelines = props.examples.map((words) => {
      let t = 0;
      const plan = words.map(([keys, shown], wi) => {
        const frames = shown.split(' '), presses = [];
        for (let i = 0; i < keys.length; i++) {
          if (i > 0 || wi > 0) t += ((i === 0 ? 150 : 92) + ((keys.charCodeAt(i) * 37) % 70)) * props.pace;
          presses.push(t);
        }
        // The key that settled the word as English is the moment worth marking.
        let turn = frames.length; while (turn > 0 && isEnglish(frames[turn - 1])) turn--;
        t += 200 * props.pace;
        const commit = t;
        return { keys, frames, presses, commit, turned: presses[turn] ?? Infinity };
      });
      return { plan, length: t + 2800 };
    });
    this.total = this.timelines.reduce((sum, x) => sum + x.length, 0);
  }
  componentDidMount() {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) { this.still = true; this.render(); return; }
    this.started = performance.now();
    const loop = (now) => { this.now = Math.max(0, now - this.started); this.render(); this.frame = requestAnimationFrame(loop); };
    this.frame = requestAnimationFrame(loop);
  }
  componentWillUnmount() { if (this.frame) cancelAnimationFrame(this.frame); }
  at(time) {
    let clock = time % this.total, index = 0;
    while (clock >= this.timelines[index].length) clock -= this.timelines[index++].length;
    return { clock, index };
  }
  next() { const { clock, index } = this.at(this.now); this.started -= this.timelines[index].length - clock; }

  renderVals() {
    const ease = (x) => 1 - Math.pow(1 - Math.max(0, Math.min(1, x)), 3);
    let { clock, index } = this.at(this.now);
    const { plan } = this.timelines[index];
    if (this.still) clock = plan[plan.length - 1].commit + 1000;
    const started = plan.filter((word) => word.presses[0] <= clock), active = started[started.length - 1];
    const typed = active.presses.filter((at) => at <= clock).length, done = active.commit <= clock;
    const words = started.map((word) => {
      const p = ease((clock - word.turned) / 380);
      return { text: word === active ? word.frames[typed - 1] : word.frames[word.frames.length - 1], className: p > 0 ? 'fixed' : '', style: p > 0 ? `--p: ${p.toFixed(3)}` : '' };
    });
    const lastKey = done ? active.commit : active.presses[typed - 1];
    return {
      words,
      keys: Array.from(active.keys.slice(0, typed), (text) => ({ text })).concat(done ? [{ text: 'space' }] : []),
      done,
      caretOn: this.still || clock - lastKey < 500 || Math.floor(this.now / 530) % 2 === 0
    };
  }
  render() {
    const values = this.renderVals();
    for (const [name, list] of this.lists) {
      while (list.children.length > values[name].length) list.lastElementChild.remove();
      values[name].forEach((item, i) => {
        const span = list.children[i] || list.appendChild(document.createElement('span'));
        if (span.textContent !== item.text) span.textContent = item.text;
        if (item.style !== undefined && span.style.cssText !== item.style) span.style.cssText = item.style;
        if ((item.className || '') !== span.className) span.className = item.className || '';
      });
    }
    this.caret.style.opacity = values.caretOn ? 1 : 0;
    this.caret.classList.toggle('after-space', values.done);
    const word = values.words[values.words.length - 1], count = values.keys.length;
    this.language = /[a-z]/i.test(word.text) ? 'en' : 'ko';
    if (count > (this.count || 0)) this.props.onKey?.(values.keys[count - 1].text, this.caret, word);
    else if (count < this.count) this.props.onKey?.(values.keys[0].text, this.caret, word);
    this.count = count;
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

// 화면 가운데에 있는 구역의 메뉴에 밑줄을 긋습니다. 메뉴에 없는 구역은 data-nav로 정하고, 정하지 않은 구역에서는 밑줄을 지웁니다.
const navLinks = Array.from(document.querySelectorAll('.nav-links a[href^="#"]'));
const navSections = Array.from(document.querySelector('main').children);
const markNav = () => {
  const section = navSections.findLast((item) => item.getBoundingClientRect().top <= innerHeight / 2);
  const current = section && (section.dataset.nav || `#${section.id}`);
  for (const link of navLinks) {
    if (link.getAttribute('href') === current) link.setAttribute('aria-current', 'true');
    else link.removeAttribute('aria-current');
  }
};
addEventListener('scroll', markNav, { passive: true });
addEventListener('resize', markNav);
markNav();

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
const live = new TypingDemo(document.querySelector('[data-live-demo]'), { examples: LIVE_EXAMPLES, pace: 1.9 });
const demos = [
  new HeroTitle(document.querySelector('[data-hero-row]'), () => hero.hop()),
  new TypingDemo(document.querySelector('[data-typing]'), {
    examples: HERO_EXAMPLES, pace: 1,
    onKey(label, caret, word) {
      if (!stage.get('hero').visible) return;
      const at = caret.getBoundingClientRect(), box = heroCanvas.getBoundingClientRect();
      hero.key(label, at.left - box.left, at.bottom - box.top);
      if (label === 'space') hero.hop(/[a-z]/i.test(word.text) ? 'N' : 'H', 11);
    }
  }),
  live,
  ...keycaps
];
['flip', 'popup'].forEach((kind, i) => {
  const toy = stage.get(kind);
  Object.defineProperty(toy, 'signal', { get: () => keycaps[i].state });
  toy.onclick = () => keycaps[i].press();
});
// 3D 스위치는 시연에서 지금 치는 단어의 언어를 따라 스스로 움직이고, 누르면 다음 예문으로 넘어갑니다.
const languageSwitch = stage.get('switch');
Object.defineProperty(languageSwitch, 'signal', { get: () => live.language });
languageSwitch.onclick = () => live.next();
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
