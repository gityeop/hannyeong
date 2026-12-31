// 홍보 영상의 검은 3D ㅎ·ㄴ. 글쇠 위에서 뛰어 빛을 모델로 보내고, 답이 정해지면 이긴 쪽이 반응합니다.
// 움직임은 모두 연출입니다. 다만 누가 이겼는지(answer, celebrate)는 모델의 실제 답을 따릅니다.
const TAU = Math.PI * 2, G = 85, HOP = .035, clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v)), smooth = (u) => { u = clamp(u); return u * u * (3 - 2 * u); };
const LID = 1.8; // 글쇠 윗면 높이

// 영상의 어두운 스튜디오: 위치, 크기, 밝기. 긴 조명 상자가 검은 몸에 비쳐 굴곡이 보입니다.
const BOXES = [[-9, 5, 3, 3.2, 11, 7], [9, 3, -3, 2.6, 12, 9], [0, 11, 1, 9, 4, 6], [-4, 3, -10, 9, 3, 5], [5, 2.5, 9, 1.3, 5, 1.6]].map(([x, y, z, w, h, i]) => {
  const l = Math.hypot(x, y, z), n = [x / l, y / l, z / l], r = [n[2], 0, -n[0]], q = Math.hypot(...r); r[0] /= q; r[2] /= q; const u = [n[1] * r[2] - n[2] * r[1], n[2] * r[0] - n[0] * r[2], n[0] * r[1] - n[1] * r[0]];
  return { n, r, u, l, w, h, i };
});
const v3 = (a) => `vec3(${a.map((v) => v.toFixed(5)).join(',')})`;
const STUDIO = `float edge(float d,float h,float b){ return smoothstep(-b,b,h-abs(d))*min(1.,h/b); }
float studio(vec3 r,float b){ float s=.02;
${BOXES.map(({ n, r, u, l, w, h, i }) => `  { float k=dot(r,${v3(n)}); if(k>.05){ vec3 p=r*(${l.toFixed(4)}/k); s+=${i.toFixed(2)}*edge(dot(p,${v3(r)}),${(w / 2).toFixed(2)},b*${l.toFixed(2)})*edge(dot(p,${v3(u)}),${(h / 2).toFixed(2)},b*${l.toFixed(2)}); } }`).join('\n')}
  return s; }`;

const PLACE = `uniform mat4 VP, stage, rigid; uniform vec3 scale; uniform float bend; out vec3 at, facing, own;
const float SX=-.98, SB=1.24, ST=4.04, SR=1.225;
void curl(inout vec3 q,inout vec3 n){ float h=q.y>SB?(q.y-SB)/(ST-SB):0.; if(h<=0.||abs(bend)<1e-5)return; float hh=min(h,1.),a=bend*hh,H=ST-SB,c=cos(a),s=sin(a),ex=(h-hh)*H,dx=q.x-SX;
  q.xy=vec2(SX+H*(1.-c)/bend+dx*c+ex*s,SB+H*s/bend-dx*s+ex*c); n.xy=vec2(n.x*c+n.y*s,-n.x*s+n.y*c); }
void put(vec3 q,vec3 n){ at=(rigid*vec4(q*scale,1.)).xyz; facing=mat3(rigid)*(n/scale); gl_Position=VP*(stage*vec4(at,1.)); }`;

export const ACTORS = {
  body: [`#version 300 es
  precision highp float; layout(location=0) in vec3 p; layout(location=1) in vec3 n; uniform float sag; ${PLACE}
  void main(){ vec3 q=p/4096., m=n; own=q; q.y-=sag*q.x*q.x*.25; curl(q,m); put(q,m); }`, `#version 300 es
  precision highp float; in vec3 at, facing, own; uniform vec3 eye, glow, beside; uniform float lift; out vec4 o; ${STUDIO}
  void main(){
    vec3 N=normalize(facing), V=normalize(eye-at), R=reflect(-V,N); float nv=max(dot(N,V),0.), f=pow(1.-nv,5.), coat=.75*(.045+.5*f), base=.022+.16*f;
    vec3 c=vec3(studio(R,.13)*coat+studio(R,.42)*base*(1.-coat))*1.05+vec3(.0021)*(1.+max(N.y,0.)*2.);
    float rim=pow(1.-nv,3.6); c+=glow*rim*(.08+1.3*smoothstep(-.3,.9,dot(N,beside)))+vec3(.55,.62,.7)*rim*.07;
    c+=lift*vec3(.25,.4,.06)*pow(max(-N.y,0.),2.)*.02; o=vec4(pow(min(c,1.),vec3(.4545)),1.); }`],
  eye: [`#version 300 es
  precision highp float; layout(location=0) in vec3 p; uniform vec4 spot; uniform vec2 look; uniform float open, round, lift; ${PLACE}
  float org(float t){ return .026*sin(2.*t+.9)+.018*sin(3.*t+2.3)+.011*sin(5.*t+.4)+.022*sin(t)-.07*pow(max(0.,sin(t)),5.)+.012*cos(t); }
  float skin(vec2 q){ if(round>.5){ float dy=2.3+lift-q.y, k=length(vec2(q.x,dy))/(2.3*(1.+org(atan(dy,q.x)))); return 2.1*sqrt(max(.0001,1.-k*k)); } float dx=q.x-SX, dy=max(0.,q.y-ST); return sqrt(max(.02,SR*SR-dx*dx-dy*dy)); }
  void main(){ vec3 e=p/4096.; vec2 d=vec2(e.x*open,e.y)*e.z, c=spot.xy+look+vec2(d.x*spot.z-d.y*spot.w,d.x*spot.w+d.y*spot.z); float h=e.z>.999?-.05:.012+.055*sqrt(1.-e.z*e.z*.98)*min(1.,.35+.65*open);
    vec3 q=vec3(c,skin(c)+h), n=vec3(0,0,1); own=q; curl(q,n); put(q,n); }`, `#version 300 es
  precision highp float; in vec3 at, facing, own; uniform vec3 eye; out vec4 o;
  void main(){ vec3 N=normalize(cross(dFdx(at),dFdy(at))), V=normalize(eye-at); o=vec4(vec3(.86+.12*abs(dot(N,normalize(vec3(-.4,.8,.6))))),1.); }`],
  cap: [`#version 300 es
  precision highp float; layout(location=0) in vec3 p; layout(location=1) in vec3 n; ${PLACE}
  void main(){ own=p/4096.; put(own,n); }`, `#version 300 es
  precision highp float; in vec3 at, facing, own; uniform vec3 eye, tint; uniform vec4 foot, sign0, sign1; uniform float lit; uniform sampler2D glyphs; out vec4 o; ${STUDIO}
  float letter(vec4 g,float x){ if(g.w<.5)return 0.; vec2 q=vec2((own.x-x)/1.5,(own.y-.86)/1.5)+vec2((12.+g.z*.5)/96.,.5); if(q.x<.01||q.x>.99||q.y<.01||q.y>.99)return 0.; return texture(glyphs,(g.xy+vec2(q.x,1.-q.y)*96.)/2048.).r; }
  void main(){
    vec3 N=normalize(facing), V=normalize(eye-at), R=reflect(-V,N); float d=max(dot(N,normalize(vec3(-.45,1.,.6))),0.), nv=max(dot(N,V),0.);
    float top=smoothstep(1.5,1.75,own.y), near=exp(-dot((own.xz-foot.xy)/foot.w,(own.xz-foot.xy)/foot.w)*1.6)*exp(-foot.z*.7);
    vec3 c=tint*(.1+.42*d+.1*max(N.y,0.))*(.55+.45*smoothstep(-.2,1.4,own.y)); c*=1.-.86*near*top; c*=lit; c+=studio(R,.42)*(.035+.3*pow(1.-nv,5.))*.6*(1.-.8*near*top);
    float front=smoothstep(.55,.8,normalize(facing).z)*step(own.y,1.6); c=mix(c,vec3(.012),front*min(1.,letter(sign0,-.66)+letter(sign1,.66))*.95);
    o=vec4(pow(min(c,1.),vec3(.4545)),1.); }`],
  lay: [`#version 300 es
  uniform vec4 rect; out vec2 t; void main(){ t=vec2(gl_VertexID%2,gl_VertexID/2); gl_Position=vec4(mix(rect.xy,rect.zw,t),0,1); }`, `#version 300 es
  precision highp float; in vec2 t; uniform sampler2D a; out vec4 o; // 화면 밝기를 번짐 앞 단계의 밝기로 되돌립니다.
  void main(){ vec4 c=texture(a,t); if(c.a<.004)discard; o=vec4(-log(1.-min(c.rgb/c.a,.965))/1.25*c.a,c.a); }`],
};

class Actor {
  constructor(kind, x, piv) { Object.assign(this, { kind, x, piv, y: 0, vy: 0, fly: false, again: false, jump: -1, high: .6, turn: 0, air: 0, long: 1, roll: 0, sq: 1, sv: 0, lean: 0, lv: 0, yaw: 0, yv: 0, open: 1, blink: 1 + Math.random() * 3, lx: 0, ly: 0, cap: 0, cv: 0, light: 0, flinch: 9, hats: new Float64Array(8), key: '', jamo: '', phase: kind === 'h' ? 0 : 1.7, happy: 9, give: 1 }); }
  leap(high, turn = 0) { this.high = high; this.turn = turn; if (this.fly) { this.vy = Math.min(this.vy, -17); this.again = true; } else this.jump = HOP; }
  step(dt, goal) { // 1/240초씩
    const vy0 = this.vy, sv0 = this.sv, lv0 = this.lv;
    if (this.jump >= 0 && (this.jump -= dt) < 0) { this.vy = Math.sqrt(2 * G * this.high); this.fly = true; this.air = 0; this.long = 2 * this.vy / G; this.sv += 3; }
    if (this.fly) {
      this.vy -= G * dt; this.y += this.vy * dt; this.air += dt; this.roll = this.turn * TAU * smooth(this.air / this.long);
      if (this.y <= 0 && this.vy < 0) { const hit = -this.vy; this.y = this.vy = 0; this.fly = false; this.roll = 0; this.turn = 0; this.sv -= Math.min(8.5, hit * .42); this.cv += Math.min(16, hit * .6) * this.give; if (this.again) { this.again = false; this.jump = HOP; } }
    }
    const want = this.fly ? 1 + Math.min(.13, Math.abs(this.vy) * .008) : goal.sq;
    this.sv += ((want - this.sq) * 430 - this.sv * 19) * dt; this.sq = clamp(this.sq + this.sv * dt, .58, 1.3);
    this.cv += (-this.cap * 900 - this.cv * 36) * dt; this.cap = clamp(this.cap + this.cv * dt, -.12, .8);
    this.lv += ((goal.lean - this.lean) * 130 - this.lv * 13) * dt; this.lean += this.lv * dt; this.yv += ((goal.yaw - this.yaw) * 160 - this.yv * 19) * dt; this.yaw += this.yv * dt;
    if (this.kind === 'h') { // 위의 두 획은 몸을 늦게 따라옵니다.
      const c = (v) => clamp(v, -260, 260), ay = c((this.vy - vy0) / dt), aq = c((this.sv - sv0) / dt * .8), ax = c((this.lv - lv0) / dt * 3), H = this.hats, f = (j, k, d, F) => { H[j + 1] += (-k * H[j] - d * H[j + 1] + F) * dt; H[j] += H[j + 1] * dt; };
      f(0, 300, 13, -ay * .16 - aq * .5); f(2, 190, 9, -ay * .24 - aq * .8); f(4, 240, 11, ax * .05); f(6, 160, 8, ax * .08);
    }
  }
}

export class Actors {
  static async load() {
    const b = await new Response((await fetch(new URL('../model/actors.bin.gz?v=20270101', import.meta.url))).body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer(), n = new Uint32Array(b, 0, 1)[0];
    return { ...JSON.parse(new TextDecoder().decode(new Uint8Array(b, 4, n))), data: b, start: 4 + n };
  }
  constructor(scene, pack) {
    this.scene = scene; this.pack = pack; const gl = this.gl = scene.gl;
    this.vao = gl.createVertexArray(); gl.bindVertexArray(this.vao); gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(pack.data, pack.start, pack.bytes), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 3, gl.SHORT, false, 12, 0); gl.enableVertexAttribArray(1); gl.vertexAttribPointer(1, 3, gl.BYTE, true, 12, 8);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint8Array(pack.data, pack.start + pack.bytes), gl.STATIC_DRAW); gl.bindVertexArray(null);
    this.h = new Actor('h', -3); this.n = new Actor('n', 3); this.both = [this.h, this.n]; this.time = 0; this.next = 0; this.rest = 0; this.since = 9; this.lead = null; this.samples = 4;
  }

  /* 사건 */
  press(key, jamo, energy) { // 두 캐릭터가 번갈아 글쇠를 누릅니다. 띄어쓰기는 함께.
    this.wake(); this.since = 0; const who = this.both[this.next ^= 1];
    for (const a of key === ' ' ? this.both : [who]) { if (key !== ' ') { a.key = key; a.jamo = jamo; } a.cv += 12 - 8 * energy; a.give = 1 - .7 * energy; if (this.scene.reduced) continue; a.sv -= 5.5; a.leap(.5 + energy * .5); }
    return this.both.indexOf(who);
  }
  answer(lane) { // 글쇠마다 나온 실제 답
    const win = lane === 'k' ? this.h : lane === 'e' ? this.n : null, flip = this.lead !== null && this.lead !== lane; this.lead = lane;
    for (const a of this.both) { const on = !win || a === win; a.light = Math.max(a.light, on ? .75 : 0); if (this.scene.reduced) continue; a.sv += on ? 2.4 : -1.4; if (flip) { if (on) { if (!a.fly) a.leap(.45); } else a.lv += a === this.h ? -2.6 : 2.6; } }
  }
  celebrate(lane, energy) { // 단어가 정해질 때: 이긴 쪽이 크게 뛰어 돕니다. 섞인 단어는 둘 다.
    this.wake(); for (const a of this.both) { const on = lane === 'm' || (lane === 'k') === (a === this.h); if (on) { a.light = 1.6; a.happy = 0; } if (this.scene.reduced) continue; if (on) { a.fly = false; a.y = Math.max(0, a.y); a.sv -= 4; a.cv += 10; a.leap(2.5 + energy, a === this.h ? -1 : 1); } else { a.sv -= 3; a.lv += a === this.h ? -1.6 : 1.6; } }
  }
  erase() { this.wake(); for (const a of this.both) { a.flinch = 0; if (this.scene.reduced) continue; a.sv -= 4.2; a.lv += a === this.h ? -3.2 : 3.2; } }
  greet() { if (this.scene.reduced) return; this.wake(); this.h.leap(.9); setTimeout(() => this.n.leap(.9), 110); }
  wake() { if (this.rest > 9 && !this.scene.reduced) for (const a of this.both) a.sv += 5; this.rest = 0; }

  update(dt, { energy, pointer, upright, reduced }) {
    this.time += dt; this.rest += dt; this.since += dt; const t = this.time, tired = smooth((this.rest - 6.5) / 4), glad = reduced ? 0 : smooth((energy - .35) / .5), busy = this.since < .55;
    for (const a of this.both) {
      const right = a === this.h ? 1 : -1; a.flinch += dt; a.happy += dt;
      const nod = tired * Math.max(0, Math.sin(t * .55 + a.phase)) ** 12, shake = a.flinch < .5 && !reduced ? Math.sin(a.flinch * 40) * .34 * Math.exp(-a.flinch * 8) : 0, side = upright ? right : 1;
      const goal = {
        sq: 1 + .012 * Math.sin(t * 3.6 + a.phase) * (1 - tired) - .045 * tired + .03 * tired * Math.sin(t * 1.35 + a.phase),
        lean: right * (.15 + .06 * nod) * tired + glad * .11 * Math.sin(t * 12 + a.phase),
        yaw: (a === this.h ? -.46 : -.3) + (busy ? side * .2 : pointer[0] * .3 * (1 - tired)) + shake + glad * .12 * Math.sin(t * 12 + a.phase),
      };
      for (let left = Math.min(dt, .1); left > 1e-6; left -= 1 / 240) a.step(Math.min(left, 1 / 240), goal);
      const k = 1 - Math.exp(-dt * 16), lx = busy ? side * .12 : pointer[0] * .15 * (1 - tired), ly = busy ? (upright ? .2 : this.lead === 'e' ? .02 : .16) : -pointer[1] * .1 * (1 - tired) - .12 * tired;
      a.lx += (lx - a.lx) * k; a.ly += (ly - a.ly) * k; if ((a.blink -= dt) < -.13) a.blink = 1.6 + Math.random() * 3.6;
      const lid = a.flinch < .16 ? .12 : a.happy > .1 && a.happy < .5 ? .3 : a.blink < 0 ? .08 : 1 - .9 * tired + .5 * nod * tired; a.open += (lid - a.open) * (1 - Math.exp(-dt * (tired > .1 && a.blink > 0 ? 5 : 45)));
      a.light *= Math.exp(-dt * (a.light > .75 ? 2.2 : 1.1));
    }
  }
  // 빛과 잔물결이 다 가라앉았는지
  get calm() { return this.both.every((a) => !a.fly && a.jump < 0 && Math.abs(a.sv) < .25 && Math.abs(a.lv) < .12 && Math.abs(a.yv) < .12 && Math.abs(a.cap) < .01 && a.light < .02 && a.flinch > .6); }

  /* 자리: 화면의 (x, y)에 발이 닿고, 1 단위가 unit 픽셀이 되도록 */
  place({ x, y, unit, spread, tilt = .22 }, camera) {
    const { eye, right, up, back, focal, shift, w, h, distance } = camera, D = distance * .86, px = (x / w * 2 - 1 - shift[0]) * D * w / h / focal, py = (1 - y / h * 2 - shift[1]) * D / focal;
    const at = eye.map((v, i) => v + right[i] * px + up[i] * py - back[i] * D), to = eye.map((v, i) => v - at[i]), far = Math.hypot(...to), s = unit * D * 2 / h / focal, z = back.map((v, i) => v * .7 + to[i] / far * .3), l = Math.hypot(...z); for (let i = 0; i < 3; i++) z[i] /= l;
    const r = [up[1] * z[2] - up[2] * z[1], up[2] * z[0] - up[0] * z[2], up[0] * z[1] - up[1] * z[0]], q = Math.hypot(...r); for (let i = 0; i < 3; i++) r[i] /= q; const u = [z[1] * r[2] - z[2] * r[1], z[2] * r[0] - z[0] * r[2], z[0] * r[1] - z[1] * r[0]];
    this.stage = new Float32Array([...r.map((v) => v * s), 0, ...u.map((v) => v * s), 0, ...z.map((v) => v * s), 0, ...at, 1]); this.eye = [r, u, z].map((a) => (a[0] * to[0] + a[1] * to[1] + a[2] * to[2]) / s); this.tilt = tilt; this.h.x = -spread; this.n.x = spread; this.unit = unit;
  }
  world(x, y, z) { const c = Math.cos(this.tilt), s = Math.sin(this.tilt), M = this.stage, q = [x, y * c - z * s, y * s + z * c]; return [0, 1, 2].map((r) => M[r] * q[0] + M[4 + r] * q[1] + M[8 + r] * q[2] + M[12 + r]); }
  spot(i, y = LID) { const a = this.both[i]; return this.world(a.x, y - a.cap, -.4); }
  frameBox(VP, W, H, margin) { // 캐릭터가 뛰어도 들어오는 네모(픽셀)
    let x0 = 1e9, x1 = -1e9, y0 = 1e9, y1 = -1e9; const far = Math.abs(this.n.x) + 3.4;
    for (const x of [-far, far]) for (const y of [-.4, 13.2]) { const p = this.world(x, y, 0), c = [0, 1, 3].map((r) => VP[r] * p[0] + VP[4 + r] * p[1] + VP[8 + r] * p[2] + VP[12 + r]), sx = (c[0] / c[2] * .5 + .5) * W, sy = (c[1] / c[2] * .5 + .5) * H; x0 = Math.min(x0, sx); x1 = Math.max(x1, sx); y0 = Math.min(y0, sy); y1 = Math.max(y1, sy); }
    x0 = clamp(Math.floor(x0 - margin), 0, W - 4); y0 = clamp(Math.floor(y0 - margin), 0, H - 4); this.box = [x0, y0, clamp(Math.ceil(x1 + margin), x0 + 4, W) - x0, clamp(Math.ceil(y1 + margin), y0 + 4, H) - y0];
    const gl = this.gl, [, , w, h] = this.box; if (this.size === w + 'x' + h + 'x' + this.samples) return; this.size = w + 'x' + h + 'x' + this.samples;
    if (this.sharp) { gl.deleteFramebuffer(this.sharp); gl.deleteFramebuffer(this.flat); gl.deleteRenderbuffer(this.color); gl.deleteRenderbuffer(this.deep); gl.deleteTexture(this.image); }
    this.sharp = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, this.sharp); const add = (format, spot) => { const r = gl.createRenderbuffer(); gl.bindRenderbuffer(gl.RENDERBUFFER, r); gl.renderbufferStorageMultisample(gl.RENDERBUFFER, this.samples, format, w, h); gl.framebufferRenderbuffer(gl.FRAMEBUFFER, spot, gl.RENDERBUFFER, r); return r; };
    this.color = add(gl.RGBA8, gl.COLOR_ATTACHMENT0); this.deep = add(gl.DEPTH_COMPONENT24, gl.DEPTH_ATTACHMENT);
    this.image = this.scene.texture(gl.RGBA8, w, h, gl.RGBA, gl.UNSIGNED_BYTE, gl.LINEAR); this.flat = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, this.flat); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.image, 0);
  }

  // 딱딱한 움직임: 기울임(tilt) → 자리 → 고개(yaw) → 몸 가운데를 축으로 구르기 → 몸 기울기
  rigid(a, dx, dy, spin) {
    const ct = Math.cos(this.tilt), st = Math.sin(this.tilt), cy = Math.cos(a.yaw), sy = Math.sin(a.yaw), mid = a.kind === 'h' ? 2.9 : 2.3, cr = Math.cos(a.roll), sr = Math.sin(a.roll), cs = Math.cos(spin), ss = Math.sin(spin);
    // 안쪽 2D: x' = R(roll)·(R(spin)·q + d - mid) + mid
    const c = cr * cs - sr * ss, s = sr * cs + cr * ss, ox = cr * dx - sr * (dy - mid), oy = sr * dx + cr * (dy - mid) + mid, Y = LID - a.cap + a.y;
    const X = [c * cy, s, -c * sy], U = [-s * cy, c, s * sy], Z = [sy, 0, cy], O = [a.x + ox * cy, Y + oy, -ox * sy], tip = (v) => [v[0], v[1] * ct - v[2] * st, v[1] * st + v[2] * ct];
    return new Float32Array([...tip(X), 0, ...tip(U), 0, ...tip(Z), 0, ...tip(O), 1]);
  }
  draw(VP, tints, sign, beside) {
    const gl = this.gl, { info, eyes, pivots, lift } = this.pack, P = this.scene.programs, [bx, by, bw, bh] = this.box, main = this.scene.targets[0];
    gl.colorMask(true, true, true, true); gl.bindFramebuffer(gl.FRAMEBUFFER, this.sharp); gl.viewport(-bx, -by, main.w, main.h); gl.disable(gl.BLEND); gl.enable(gl.DEPTH_TEST); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT); gl.bindVertexArray(this.vao);
    const mesh = (n) => gl.drawElements(gl.TRIANGLES, info[n].count, gl.UNSIGNED_SHORT, info[n].first * 2), use = (n) => { const { p, u } = P[n]; gl.useProgram(p); gl.uniformMatrix4fv(u.VP, false, VP); gl.uniformMatrix4fv(u.stage, false, this.stage); gl.uniform3fv(u.eye, this.eye); return u; };
    const pose = this.both.map((a) => { const sx = 1 + (1 - a.sq) * (a.kind === 'h' ? .7 : .55), scale = [sx, a.sq, sx]; return a.kind === 'h' ? { a, scale, bend: 0, M: this.rigid(a, 0, 0, -a.lean) } : { a, scale, bend: a.lean * 1.45, M: this.rigid(a, 0, 0, 0) }; });
    let u = use('body'); gl.uniform3fv(u.beside, beside);
    pose.forEach(({ a, scale, bend, M }, i) => {
      gl.uniformMatrix4fv(u.rigid, false, M); gl.uniform3fv(u.scale, scale); gl.uniform1f(u.bend, bend); gl.uniform1f(u.sag, 0); const g = .3 + a.light; gl.uniform3f(u.glow, tints[i][0] * g, tints[i][1] * g, tints[i][2] * g); gl.uniform1f(u.lift, i ? .4 : 1); mesh('body-' + a.kind);
      if (a.kind !== 'h') return; const lim = (v, m) => m * Math.tanh(v / m), H = a.hats, top = 4.6, tx = Math.sin(a.lean) * top * a.sq, ty = Math.cos(a.lean) * top * a.sq - top, d1 = Math.max(lim(H[0], .34), -.1), d2 = Math.max(lim(H[2], .62), d1 - .1);
      [[d1, lim(H[4], .18), 1.06, 1], [d2, lim(H[6], .3), 1.18, 1.06]].forEach(([dy, rot, kx, ky], k) => { gl.uniformMatrix4fv(u.rigid, false, this.rigid(a, pivots[k][0] + tx * kx - rot * (k ? .8 : .5), pivots[k][1] + ty * ky + dy, -a.lean * .85 + rot)); gl.uniform3f(u.scale, 1, 1, 1); gl.uniform1f(u.sag, dy * -.25); mesh('hat-' + k); });
    });
    u = use('eye'); gl.uniform1f(u.lift, lift); pose.forEach(({ a, scale, bend, M }) => { gl.uniformMatrix4fv(u.rigid, false, M); gl.uniform3fv(u.scale, scale); gl.uniform1f(u.bend, bend); gl.uniform2f(u.look, a.lx * (a.kind === 'h' ? .4 : 1), a.ly * (a.kind === 'h' ? .5 : 1)); gl.uniform1f(u.open, Math.max(.1, a.open)); gl.uniform1f(u.round, +(a.kind === 'h')); for (const k of [0, 1]) { gl.uniform4fv(u.spot, eyes[`eye-${a.kind}${k}`]); mesh(`eye-${a.kind}${k}`); } });
    u = use('cap'); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.scene.glyphs); gl.uniform1i(u.glyphs, 0); gl.uniform3f(u.scale, 1, 1, 1); gl.uniform1f(u.bend, 0);
    this.both.forEach((a, i) => { const flat = { ...a, yaw: 0, roll: 0, y: -LID, kind: a.kind }; gl.uniformMatrix4fv(u.rigid, false, this.rigid(flat, 0, 0, 0)); gl.uniform3fv(u.tint, i ? [.86, .88, .86] : [.565, .855, .042]); gl.uniform4f(u.foot, i ? -.35 : 0, .1, a.y, i ? 1.75 : 1.9); gl.uniform1f(u.lit, 1 + .12 * Math.min(1, a.light)); gl.uniform4fv(u.sign0, sign(a.key)); gl.uniform4fv(u.sign1, sign(a.jamo)); mesh('cap'); });
    gl.disable(gl.DEPTH_TEST); gl.bindFramebuffer(gl.READ_FRAMEBUFFER, this.sharp); gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, this.flat); gl.blitFramebuffer(0, 0, bw, bh, 0, 0, bw, bh, gl.COLOR_BUFFER_BIT, gl.NEAREST); gl.invalidateFramebuffer(gl.READ_FRAMEBUFFER, [gl.COLOR_ATTACHMENT0, gl.DEPTH_ATTACHMENT]);
    gl.bindFramebuffer(gl.FRAMEBUFFER, main.f); gl.viewport(0, 0, main.w, main.h); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA); gl.bindVertexArray(this.scene.empty); { const { p, u: q } = P.lay; gl.useProgram(p); gl.bindTexture(gl.TEXTURE_2D, this.image); gl.uniform1i(q.a, 0); gl.uniform4f(q.rect, bx / main.w * 2 - 1, by / main.h * 2 - 1, (bx + bw) / main.w * 2 - 1, (by + bh) / main.h * 2 - 1); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4); }
    gl.blendFunc(gl.ONE, gl.ONE); gl.colorMask(true, true, true, false);
  }
}
