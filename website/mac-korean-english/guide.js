// 화면 테마 단추. 첫 페이지와 같은 저장 값을 씁니다.
const THEME_KEY = 'hannyeong.theme';
const toggle = document.querySelector('[data-theme-toggle]');
const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
const currentTheme = () => document.documentElement.dataset.theme || (systemDark.matches ? 'dark' : 'light');
const label = () => toggle.setAttribute('aria-label', currentTheme() === 'dark' ? '밝은 화면으로 바꾸기' : '어두운 화면으로 바꾸기');
toggle.addEventListener('click', () => {
  const next = currentTheme() === 'dark' ? 'light' : 'dark';
  document.documentElement.dataset.theme = next;
  try { localStorage.setItem(THEME_KEY, next); } catch (error) { /* 저장할 수 없으면 이번 방문에만 적용합니다. */ }
  label();
});
systemDark.addEventListener('change', label);
label();
