// 모든 파일 주소의 ?v= 값을 한 번에 바꿉니다. 파일을 고쳐 공개할 때마다 새 값을 씁니다.  node version.mjs 20270101
import fs from 'node:fs';
const root = new URL('../', import.meta.url), version = process.argv[2]; if (!/^[\w-]+$/.test(version || '')) throw new Error('버전을 적으세요.');
for (const name of ['index.html', 'style.css', ...fs.readdirSync(new URL('js/', root)).map((n) => `js/${n}`)]) { const file = new URL(name, root); fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace(/\?v=[\w-]+/g, `?v=${version}`)); }
