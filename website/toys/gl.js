// A small WebGL2 renderer: two soft shadow maps (key light and sky), softbox reflections, one text legend per mesh.
// Everything draws into one offscreen canvas and is copied to each toy's own 2D canvas.
import { Mat, lookAt, perspective, ortho } from './math.js';

const VS = `#version 300 es
in vec3 aP, aN; uniform mat4 uM, uVP; uniform mat3 uN; out vec3 vW, vN, vL, vLN;
void main() { vec4 w = uM * vec4(aP, 1.); vW = w.xyz; vN = uN * aN; vL = aP; vLN = aN; gl_Position = uVP * w; }`;
const DEPTH_FS = `#version 300 es
precision lowp float; void main() {}`;
const FS = `#version 300 es
precision highp float; precision highp sampler2DShadow;
in vec3 vW, vN, vL, vLN; out vec4 o;
uniform vec3 uEye, uKey, uColor, uInk; uniform mat4 uKeyVP, uSkyVP; uniform sampler2DShadow uKeyMap, uSkyMap; uniform sampler2D uText;
uniform vec4 uTextRect; uniform vec3 uSoft; uniform int uTextAxis; uniform float uRough, uCoat, uEmit, uDark, uRim, uCatch, uFade, uSpan;
float box(vec3 d, vec3 p, vec2 s, float soft) {
  float L = length(p); vec3 n = p / L; float k = dot(d, n); if (k <= .02) return 0.;
  vec3 h = d * (L / k) - p, r = normalize(abs(n.y) > .99 ? vec3(1, 0, 0) : cross(vec3(0, 1, 0), n)), u = cross(n, r); soft *= L;
  vec2 q = abs(vec2(dot(h, r), dot(h, u))) - s; return (1. - smoothstep(-soft, soft, q.x)) * (1. - smoothstep(-soft, soft, q.y)); }
vec3 studio(vec3 d, float a) { // long softboxes in a dark room: edges and curvature read as light
  float s = .06 + a * .9, e = .02;
  e += box(d, vec3(-9, 5, 3), vec2(1.6, 5.5), s) * 7. + box(d, vec3(9, 3, -3), vec2(1.3, 6), s) * 9. + box(d, vec3(0, 11, 1), vec2(4.5, 2), s) * 6. + box(d, vec3(-4, 3, -10), vec2(4.5, 1.5), s) * 5. + box(d, vec3(5, 2.5, 9), vec2(.65, 2.5), s) * 1.6 + box(d, vec3(0, -9, 2), vec2(7, 5), s) * .16;
  return vec3(e); }
vec3 room(vec3 d, float a) { float s = .1 + a; return vec3(.78 + box(d, vec3(-8, 7, 5), vec2(4), s) * 1.3 + box(d, vec3(0, 10, 0), vec2(5), s) * .5); }
float hash(vec2 p) { return fract(52.9829189 * fract(dot(p, vec2(.06711056, .00583715)))); }
float shade(sampler2DShadow m, mat4 vp, float rad, float bias) {
  vec4 q = vp * vec4(vW, 1.); vec3 c = q.xyz * .5 + .5; if (any(lessThan(c, vec3(0))) || any(greaterThan(c, vec3(1)))) return 1.;
  float t = hash(gl_FragCoord.xy) * 6.2832, s = 0.; for (int i = 0; i < 16; i++) { float f = float(i), r = sqrt((f + .5) / 16.) * rad, a = f * 2.39996 + t; s += texture(m, vec3(c.xy + vec2(cos(a), sin(a)) * r, c.z - bias)); }
  return s / 16.; }
vec3 enc(vec3 c) { c = clamp(c, 0., 1.); return mix(c * 12.92, 1.055 * pow(c, vec3(1. / 2.4)) - .055, step(.0031308, c)); }
void main() {
  if (uCatch > 0.) { // the floor only catches shadow
    float k = 1. - shade(uKeyMap, uKeyVP, uSoft.x * 2.2, .002), a = 1. - shade(uSkyMap, uSkyVP, uSoft.y, .002);
    float f = 1. - smoothstep(uFade * .55, uFade, length(vW.xz * vec2(1., 1.2) - uSoft.z * vec2(1., 0.)));
    o = vec4(0, 0, 0, (k * .2 + a * .34) * uCatch * f); return; }
  vec3 n = normalize(vN), v = normalize(uEye - vW); if (!gl_FrontFacing) n = -n;
  float nv = clamp(dot(n, v), 0., 1.), nl = max(dot(n, uKey), 0.);
  float off = .02 + .05 * (1. - nl);
  float sk = nl > 0. ? shade(uKeyMap, uKeyVP, uSoft.x, .0012 + .003 * (1. - nl)) : 0., sd = shade(uSkyMap, uSkyVP, uSoft.y * .7, .004);
  vec3 base = uColor; float ink = 0.;
  if (uTextAxis > 0) { vec2 uv = uTextAxis == 1 ? vec2(vL.x, -vL.z) : uTextAxis == 2 ? vL.xy : vec2(-vL.x, vL.y); float side = uTextAxis == 1 ? vLN.y : uTextAxis == 2 ? vLN.z : -vLN.z;
    uv = (uv - uTextRect.xy) / uTextRect.zw + .5; ink = texture(uText, vec2(uv.x, 1. - uv.y)).r * step(.35, side); }
  base = mix(base, uInk, ink);
  float ao = mix(.62, 1., sd), ground = mix(.72, 1., smoothstep(-.1, 1.6, vW.y)); if (n.y > 0.) ground = mix(ground, 1., n.y);
  vec3 dif = base * ((.60 + .16 * dot(n, normalize(vec3(-.3, .8, .5)))) * ao * ground + .50 * nl * sk + .20 * max(n.y, 0.) * sd);
  vec3 r = reflect(-v, n), h = normalize(v + uKey); float fr = pow(1. - nv, 5.) * (uDark > .5 ? .3 : .6), F = .04 + .96 * fr * (1. - uRough * .6), Fc = .04 + .96 * fr;
  vec3 e1 = uDark > .5 ? studio(r, uRough) * 1.05 : room(r, uRough) * .5, e2 = uDark > .5 ? studio(r, .16) * 1.05 : room(r, .16) * .5;
  float a2 = pow(uRough, 4.), nh = max(dot(n, h), 0.), g = a2 / (3.1416 * pow(nh * nh * (a2 - 1.) + 1., 2.));
  vec3 c = dif * (1. - F) + e1 * F * (uDark > .5 ? mix(.55, 1., sd) : 1.) + e2 * Fc * uCoat * mix(.5, 1., sd) + vec3(g * .02 * nl * sk);
  c += uRim * pow(1. - nv, 2.6) * (.35 + .65 * smoothstep(-.4, .8, n.y)) * uDark;
  c = mix(c, base * 1.02, uEmit);
  o = vec4(enc(c) + (hash(gl_FragCoord.yx + 7.) - .5) * .012, 1.); }`;

const KEY_SIZE = 1536, SKY_SIZE = 512;

export class Renderer {
  constructor() {
    this.canvas = document.createElement('canvas'); this.canvas.width = this.canvas.height = 16;
    const gl = this.gl = this.canvas.getContext('webgl2', { alpha: true, antialias: true, premultipliedAlpha: true, powerPreference: 'high-performance' });
    if (!gl) throw new Error('WebGL2를 쓸 수 없습니다.');
    this.main = this.program(VS, FS); this.depth = this.program(VS, DEPTH_FS);
    this.keyMap = this.shadowMap(KEY_SIZE); this.skyMap = this.shadowMap(SKY_SIZE);
    this.buffers = new WeakMap(); this.texts = new Map(); gl.enable(gl.DEPTH_TEST); this.dark = false;
    this.floor = { pos: new Float32Array([-1, 0, -1, 1, 0, -1, 1, 0, 1, -1, 0, 1]), nrm: new Float32Array([0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]), idx: new Uint32Array([0, 2, 1, 0, 3, 2]) };
  }
  program(vs, fs) {
    const gl = this.gl, p = gl.createProgram();
    for (const [type, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s)); gl.attachShader(p, s); }
    gl.bindAttribLocation(p, 0, 'aP'); gl.bindAttribLocation(p, 1, 'aN'); gl.linkProgram(p); if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
    const u = {}; for (let i = 0; i < gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS); i++) { const { name } = gl.getActiveUniform(p, i); u[name] = gl.getUniformLocation(p, name); }
    return { p, u };
  }
  shadowMap(size) {
    const gl = this.gl, tex = gl.createTexture(), fb = gl.createFramebuffer(); gl.bindTexture(gl.TEXTURE_2D, tex); gl.texStorage2D(gl.TEXTURE_2D, 1, gl.DEPTH_COMPONENT24, size, size);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_COMPARE_MODE, gl.COMPARE_REF_TO_TEXTURE], [gl.TEXTURE_COMPARE_FUNC, gl.LEQUAL]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    gl.bindFramebuffer(gl.FRAMEBUFFER, fb); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, tex, 0); gl.drawBuffers([gl.NONE]); gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return { tex, fb, size };
  }
  bind(mesh) {
    const gl = this.gl; let b = this.buffers.get(mesh);
    if (!b) {
      b = { vao: gl.createVertexArray(), pos: gl.createBuffer(), nrm: gl.createBuffer(), idx: gl.createBuffer(), n: mesh.idx.length, version: -1 }; this.buffers.set(mesh, b); gl.bindVertexArray(b.vao);
      for (const [i, k] of [[0, 'pos'], [1, 'nrm']]) { gl.bindBuffer(gl.ARRAY_BUFFER, b[k]); gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, 3, gl.FLOAT, false, 0, 0); }
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, b.idx); gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, mesh.idx, gl.STATIC_DRAW);
    } else gl.bindVertexArray(b.vao);
    const version = mesh.version || 0;
    if (b.version !== version) { b.version = version; const use = version ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW; gl.bindBuffer(gl.ARRAY_BUFFER, b.pos); gl.bufferData(gl.ARRAY_BUFFER, mesh.pos, use); gl.bindBuffer(gl.ARRAY_BUFFER, b.nrm); gl.bufferData(gl.ARRAY_BUFFER, mesh.nrm, use); }
    return b.n;
  }
  // Legends are drawn with the page's own fonts, white on black, and used as a mask.
  text(t) {
    const key = `${t.lines.map((l) => l.join('|')).join('/')}:${t.w}x${t.h}`; let tex = this.texts.get(key); if (tex) return tex;
    const gl = this.gl, H = 256, W = Math.min(1024, Math.round(H * t.w / t.h)), c = document.createElement('canvas'); c.width = W; c.height = H; const x = c.getContext('2d'); x.fillStyle = '#000'; x.fillRect(0, 0, W, H); x.fillStyle = '#fff'; x.textAlign = 'center'; x.textBaseline = 'middle';
    for (const [str, size, px, py, font = '900', face = '"Noto Sans KR", "Apple SD Gothic Neo", sans-serif'] of t.lines) { x.font = `${font} ${size * H}px ${face}`; x.fillText(str, px * W, py * H); }
    x.strokeStyle = '#000'; x.lineWidth = 6; x.strokeRect(0, 0, W, H);
    tex = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, tex); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1); gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, gl.RED, gl.UNSIGNED_BYTE, c); gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 4); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    this.texts.set(key, tex); return tex;
  }
  forgetTexts() { for (const t of this.texts.values()) this.gl.deleteTexture(t); this.texts.clear(); }
  // view: { eye, at, fov, span, focus, key, floor, fade }; list: [{ mesh, m, mat, text, shadow }]
  render(list, view, w, h, target) {
    const gl = this.gl; if (this.canvas.width < w || this.canvas.height < h) { this.canvas.width = Math.max(this.canvas.width, w); this.canvas.height = Math.max(this.canvas.height, h); }
    const V = lookAt(view.eye, view.at), VP = perspective(view.fov, w / h, 1, 400).mul(V), F = view.focus || view.at, S = view.span, kl = Math.hypot(...view.key), key = view.key.map((v) => v / kl);
    const keyVP = ortho(S, 1, 160).mul(lookAt(F.map((v, i) => v + key[i] * 80), F)), skyVP = ortho(S, 1, 160).mul(lookAt([F[0], F[1] + 80, F[2] + .01], F, [0, 0, -1]));
    const D = this.depth; gl.useProgram(D.p); gl.enable(gl.POLYGON_OFFSET_FILL); gl.polygonOffset(1.5, 3); gl.disable(gl.BLEND); gl.disable(gl.CULL_FACE); gl.disable(gl.SCISSOR_TEST);
    for (const [map, vp] of [[this.keyMap, keyVP], [this.skyMap, skyVP]]) { gl.bindFramebuffer(gl.FRAMEBUFFER, map.fb); gl.viewport(0, 0, map.size, map.size); gl.clear(gl.DEPTH_BUFFER_BIT); gl.uniformMatrix4fv(D.u.uVP, false, vp.e); for (const it of list) { if (it.shadow === false) continue; const n = this.bind(it.mesh); gl.uniformMatrix4fv(D.u.uM, false, it.m.e); gl.drawElements(gl.TRIANGLES, n, gl.UNSIGNED_INT, 0); } }
    gl.disable(gl.POLYGON_OFFSET_FILL); gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.viewport(0, 0, w, h); gl.enable(gl.SCISSOR_TEST); gl.scissor(0, 0, w, h); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    const { p, u } = this.main; gl.useProgram(p); gl.uniformMatrix4fv(u.uVP, false, VP.e); gl.uniformMatrix4fv(u.uKeyVP, false, keyVP.e); gl.uniformMatrix4fv(u.uSkyVP, false, skyVP.e); gl.uniform3fv(u.uEye, view.eye); gl.uniform3fv(u.uKey, key);
    [this.keyMap.tex, this.skyMap.tex].forEach((t, i) => { gl.activeTexture(gl.TEXTURE0 + i); gl.bindTexture(gl.TEXTURE_2D, t); }); gl.uniform1i(u.uKeyMap, 0); gl.uniform1i(u.uSkyMap, 1); gl.uniform1i(u.uText, 2); gl.activeTexture(gl.TEXTURE2);
    gl.uniform3f(u.uSoft, .55 / S, 1.5 / S, F[0]); gl.uniform1f(u.uCatch, 0); gl.uniform1f(u.uFade, view.fade || S); gl.uniform1f(u.uRim, view.rim ?? 0);
    for (const it of list) {
      const m = it.mat, n = this.bind(it.mesh); gl.uniformMatrix4fv(u.uM, false, it.m.e); gl.uniformMatrix3fv(u.uN, false, it.m.normal()); gl.uniform3fv(u.uColor, m.color); gl.uniform1f(u.uRough, m.rough); gl.uniform1f(u.uCoat, m.coat || 0); gl.uniform1f(u.uEmit, m.emit || 0); gl.uniform1f(u.uDark, m.dark ? 1 : 0);
      if (it.text) { const t = it.text; gl.bindTexture(gl.TEXTURE_2D, this.text(t)); gl.uniform1i(u.uTextAxis, t.axis || 1); gl.uniform4f(u.uTextRect, t.x || 0, t.y || 0, t.w, t.h); gl.uniform3fv(u.uInk, it.ink || INK); } else gl.uniform1i(u.uTextAxis, 0);
      gl.drawElements(gl.TRIANGLES, n, gl.UNSIGNED_INT, 0);
    }
    if (view.floor) { gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA); gl.depthMask(false); const n = this.bind(this.floor); const m = new Mat().t(F[0], 0, F[2]).s(S * 3); gl.uniformMatrix4fv(u.uM, false, m.e); gl.uniformMatrix3fv(u.uN, false, m.normal()); gl.uniform1i(u.uTextAxis, 0); gl.uniform1f(u.uCatch, view.floor); gl.drawElements(gl.TRIANGLES, n, gl.UNSIGNED_INT, 0); gl.depthMask(true); }
    if (target.canvas.width !== w || target.canvas.height !== h) { target.canvas.width = w; target.canvas.height = h; } else target.clearRect(0, 0, w, h);
    target.drawImage(this.canvas, 0, this.canvas.height - h, w, h, 0, 0, w, h);
  }
}

const hex = (c) => [c >> 16 & 255, c >> 8 & 255, c & 255].map((v) => { v /= 255; return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; });
const INK = hex(0x19191B), PAPER = hex(0xffffff);
export const LOOK = {
  body: { color: hex(0x060607), rough: .42, coat: .75, dark: true },
  eye: { color: [1, 1, 1], rough: .35, emit: .9 },
  white: { color: hex(0xf6f6f3), rough: .5 },
  lime: { color: hex(0xC6FF3D), rough: .42, emit: .42 },
  ink: { color: hex(0x161618), rough: .45, coat: .4, dark: true },
  screen: { color: hex(0x0c0c0e), rough: .3, coat: .8, dark: true }
};
export { INK, PAPER };
