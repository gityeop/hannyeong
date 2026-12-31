// 모델 앞뒤에서 앱이 쓰는 규칙. 저장소의 HannyeongCore(RegisteredEntityReading, ShiftedDoubleConsonant, AcronymReading)를 옮겼습니다.
import { keysFor, compose } from './hangul.js?v=20270101';
const set = (s) => new Set(s.trim().split(/\s+/));
const PARTICLES = set('은 는 이 가 을 를 와 과 하고 이랑 랑 에 에도 에서 에서도 에서는 에서부터 에게 한테 로 으로 로도 으로도 도 만 의 부터 까지 보다 처럼 마다 이나 나 이고 이며 이라서');
const isLetter = (c) => /\p{L}/u.test(c), syllables = (t) => /^[가-힣]+$/.test(t);
const stray = (c) => c >= 'ㄱ' && c <= 'ㅣ';
export const whole = (list) => list[1];

export function name(raw, before, list, korean) {
  if (before && /[\p{L}\p{N}_]$/u.test(before)) return null;
  for (const stem of ['chatgpt', 'gpt', 'tlc']) if (raw.startsWith(stem)) {
    if (raw === stem) return 0;
    const i = list.findIndex((c) => c.boundary === stem.length), tail = list[i].text.slice(stem.length);
    if (PARTICLES.has(tail) || (tail.length >= 2 && (korean[tail] || 0) >= 5)) return i;
  }
  return null;
}

const followsEnglish = (before) => { const c = [...before].reverse().find(isLetter); return !!c && c.charCodeAt(0) < 128; };
export function lateShift(raw, before) { // TL → Tl: Shift를 늦게 뗀 쌍자음
  if (followsEnglish(before)) return raw;
  const keys = [...raw], upper = (c) => c !== undefined && c >= 'A' && c <= 'Z';
  for (let i = 0; i < keys.length - 1; i++) {
    if (!'QWERT'.includes(keys[i]) || !upper(keys[i + 1]) || !'kijuhynbml'.includes(keys[i + 1].toLowerCase())) continue;
    if ((i && upper(keys[i - 1])) || upper(keys[i + 2])) continue;
    keys[i + 1] = keys[i + 1].toLowerCase();
  }
  return keys.join('');
}
export function doubledWord(keys, before, english, korean) {
  if (keys.length < 2 || !'QWERT'.includes(keys[0]) || !'kijuhynbmlop'.includes(keys[1]) || followsEnglish(before)) return false;
  const text = compose(keys);
  if (!syllables(text)) return false;
  const stem = text.length >= 2 && text.endsWith('다') ? text.slice(0, -1) : text, found = korean[text] ?? korean[stem];
  return found !== undefined && found >= (english[keys.toLowerCase()] || 0) - .1;
}

const ACRONYMS = set(`abi acl adb adhd adsl aes agi api apk apm arpu asap ascii asic asmr asr atm avi avif aws bbc bbq bcc bgm bgp bios bmi bmp bmw bom bpm bsd btc bts btw cad cctv cdc cdma cdn ceo cfo cgi cjk cli cmyk cnn coo cpi cpm cpp cpu cqrs crc crm crt crud csa csi csr css csv cta cto ctr ctrl cve cvs cvss cwe dci ddl ddos ddr dkim dll dmarc dom dpi dpo dram drm dsl dslr dsp dto dvd dvi ebpf eda edr eeprom elb eol epub erp esc esg esim esl esm eta etc etf eth etl exe faq fbi fda fomo fsm ftp ftth fyi gan gcc gcp gdb gdp gdpr ggml gguf gmo gnu gpio gpl gpu grpc gsm gtm gtx gui hba hbm hbo hdd hdmi hdr heic hfc hhkb hls hmac hnsw hpa hr hsl hsm hsts hsv html http https hud hvac hz iaas iam ibm icmp icu ide idf idp ieee ietf imap imax imdb imei imf imu iops ios iot ipa ipad ipc ipo ips ipsec iptv ipv irc irs isbn iso isp itx jdk jpa jpeg jpg jre js json jsonl jsp jsx jtag jtbc jvm jwks jwt kbo kbs kcal kfc kgb khz kms knn kpi kpop kvm kyc lan lcd ldap led lfs lg lhc llm lpddr lru lsp lstm lte ltv lvm lxc mbc mbti mcp mcu md mdx mfa mhz mb mkv ml mlb mle mlops mlp mmorpg mms mpeg mpg mq mqtt mri mrr msa msg msi mtls mtu mtv mvc mvp mvvm nas nasa nato nba nbsp nda ndjson ndk nfc nfl nfs nft ngo nhl nhn nlp nlu nosql npc npm nps npu npx nsa nsfw ntfs ntp nvme nyc oauth obd ocr odm oecd oem oidc okr oled omg onnx oop opec orm osi ospf oss osx ota otf otp ott paas pbr pcb pci pcie pcm pct pdf pem pga pgp phd php pid pkg plc png pnpm poc ppi ppl ppm ppo ppt pptx psd psu ptr ptsd pvc pve pvp px pypi qa qr rag ram rce rds rem repo rfc rfid rgb rgba rlhf rnn roi rom rpm rsa rss rsvp rtc rtmp rtos rtp rtsp rtt rtx saas saml sata sbom scp scss sdf sdk sdn seo sft sftp sku slo smb snmp sop spi sql sqs sram src srgb srt ssd sse ssh ssid ssl ssn sso ssr ssrf std stderr stdin stdout stg stl stt svg svm svn sxsw tar tcp tdd tdma tdp tftp tmp toml tpm tpu tsv tsx ttf ttl tts tty tui tvn txt uart uat udid udp ufc ufo uhd ui uk uml unhcr uri url usb usbc usd usdt usr utc utf utm uuid uv uwb ux vad vfx vga vip vlm volte vpn vr vram vsc vtt waf wan wasm wav webp webrtc wep wsl wto wwdc xsl xsrf xss yaml yml ytd zfs zip zsh`);
const ENDINGS = new Set([...PARTICLES, ...set('입니다 인데 이라 라 이라고 라고 이라는 라는 이란 란 이야 야 이면 면 이요 요 용 들 에는 에게서 으로는 로는 과는 와는 하고 하는 하면 해 해서 했 할 한 합니다')]);
const STARTS = new Set([...ENDINGS].flatMap((e) => { const k = keysFor(e); return [...k].slice(1).map((_, i) => k.slice(0, i + 1)); }));
export function acronym(raw, predicted, list, complete) { // vpn이 페ㅜ가 되지 않게
  const text = list[1].text, hold = list[predicted].text;
  if (predicted === 0 || ![...text].some(stray)) return null;
  const keys = raw.toLowerCase();
  if (ACRONYMS.has(keys)) return 0;
  if (raw.length <= 2 || [...text].every(stray)) return null;
  for (let split = raw.length - 1; split >= 2; split--) if (ACRONYMS.has(keys.slice(0, split))) {
    const i = split + 1, tail = list[i].text.slice(split);
    if (ENDINGS.has(tail) || (!complete && STARTS.has(raw.slice(split)))) return hold.startsWith(raw.slice(0, split)) ? null : i;
  }
  return null;
}
