// 어둠 속에 떠 있는 모델 한 덩어리. 3D 라이브러리 없이 WebGL2로 그립니다.
//
// 실제 값: 뉴런의 밝기와 튀어나온 정도(z), 층 사이의 선(attention), 고리 위 점(토큰이 바뀐 양), 거르는 벽(p),
//          판정 렌즈의 빛줄기(h, 점수에 보탠 몫), 끝의 두 말의 크기(확률).
// 연출:    빛이 지나가는 속도, 불티, 번짐, 카메라, 낱말이 정해질 때 거꾸로 도는 물결, 캐릭터(actors.js).
import { LAYERS, WIDTH, EDGES } from './encoder.js?v=20270101';
import { FILTER_ROWS } from './pack.js?v=20270101';
import { ACTORS, Actors } from './actors.js?v=20270101';

const SLOTS = 6, LANES = 6, TOKENS = 160, SPARKS = 2400;
const X = { input: -9.8, wall: -7.5, first: -5.5, gap: .94, lens: 5.75, out: 7.35, text: 7.75 };
const SPEED = (X.out - X.input) / .38, GATE = (X.wall - .5 - X.input) / SPEED, ARRIVE = (X.out - X.input) / SPEED;
const FOV = .4, DIM = .03, CELL = 96, ATLAS = 2048, SPRITES = 420, AREA = [3.4e6, 2.3e6, 1.6e6, 1e6]; // 단계마다 그리는 픽셀 수의 상한
const LIME = [.6, 1, .06], WHITE = [.86, .93, 1], MIX = [.72, 1, .45];
export const STAGES = [
  { id: 'keys', x: X.input, name: '글쇠', line: '친 글쇠가 그대로 들어와요.' },
  { id: 'wall', x: X.wall, name: '거르기', line: '영어 뒤에 한글이 붙은 후보를 작은 신경망이 4개까지 남겨요.' },
  ...Array.from({ length: LAYERS }, (_, l) => ({ id: 'layer', x: X.first + l * X.gap, name: `${l + 1}층`, line: '점은 뉴런, 선은 토큰이 서로를 본 정도예요. 평소와 다를수록 밝아요.' })),
  { id: 'lens', x: X.lens, name: '판정', line: '128개의 빛줄기가 후보마다 점수 하나로 모여요.' },
  { id: 'out', x: X.out + 1, name: '답', line: '점수가 높은 쪽이 켜져요.' },
];

const COMMON = `#version 300 es
precision highp float; precision highp int; precision highp sampler2DArray;
#define S ${SLOTS}
// 모든 그림이 함께 쓰는 값. 한 장에 한 번만 보냅니다.
layout(std140) uniform Common { mat4 VP; vec4 view; // 가로, 세로, 점 배율, 시간
  float age[S]; float has[S]; float seq[S]; float amp[S]; float level[6]; int rows[S];
  vec3 backColor; float upright; float axis, back, backPower, calm; float boost, steady; int newest; };
const vec3 LIME=vec3(${LIME}), WHITE=vec3(${WHITE}), MIX=vec3(${MIX});
vec3 place(float x,float a,float b){ return upright>.5?vec3(-a,x*axis,b):vec3(x*axis,a,b); }
float at(float x){ return (x-(${X.input.toFixed(2)}))/${SPEED.toFixed(3)}; }
bool front(int slot,float x){ if(age[slot]<at(x))return false; for(int s=0;s<S;s++) if(seq[s]>seq[slot]&&has[s]>.5&&age[s]>=at(x)) return false; return true; }
vec3 tone(int lane){ return lane==0?WHITE:lane==1?LIME:MIX; }
vec2 middle(int lane){ return lane==0?vec2(-1.95,0.):lane==1?vec2(1.95,0.):vec2(0.,(float(lane-2)-1.5)*1.02); }
float radius(int lane){ return lane<2?1.5:.4; }
float glow(float d,float k){ return d<0.?0.:exp(-d*k)*smoothstep(0.,.012,d); }
`;
const POINT = `#version 300 es
precision highp float; in vec4 c; out vec4 o;
void main(){ vec2 p=gl_PointCoord*2.-1.; float r=dot(p,p); if(r>1.)discard; float k=1.-r; o=vec4(c.rgb*(k*k*.75+smoothstep(.55,1.,k)*.9)*c.a,1.); }`;
const FLAT = `#version 300 es
precision highp float; in vec4 c; in float side; out vec4 o;
void main(){ o=vec4(c.rgb*c.a*(1.-side*side),1.); }`;

const SHADERS = {
  // 뉴런 12층 × 후보 6 × 256
  neuron: [COMMON + `uniform sampler2DArray Z; out vec4 c;
  void main(){
    int unit=gl_VertexID%256, k=gl_VertexID/256, lane=k%6, layer=k/6; float x=${X.first.toFixed(2)}+float(layer)*${X.gap.toFixed(2)};
    float hot=0., rest=0., push=0., bestSeq=-1.;
    for(int s=0;s<S;s++){ if(has[s]<.5||lane>=rows[s])continue; float d=age[s]-at(x); if(d<0.)continue;
      float z=(texelFetch(Z,ivec3(unit,lane*12+layer,s),0).r*255.-128.)/32.; float m=min(abs(z),4.);
      float hi=max(m-.55,0.); hi*=hi; float g=glow(d,9.)*min(hi*.55,1.9)*amp[s]; hot+=g; push+=z*exp(-d*9.)*sin(min(d*26.,3.14159));
      if(seq[s]>bestSeq){ bestSeq=seq[s]; rest=(.05+min(hi,4.))*(.07+.2*steady+.3*level[lane]*(1.-.6*steady)); } }
    float wave=back>-90.?exp(-pow((x-back)*.75,2.))*backPower:0.;
    float R=radius(lane), r=R*.9*sqrt((float(unit)+.5)/256.), t=float(unit)*2.39996323+float(layer)*.13; vec2 m=middle(lane);
    vec3 p=place(x+push*.16*(1.-calm),m.x+cos(t)*r,m.y+sin(t)*r);
    gl_Position=VP*vec4(p,1.); vec3 base=tone(lane); float idle=(lane<2?.17:.07)*(1.-.5*(1.-calm)*(1.-sin(view.w*.8-float(layer)*.55)));
    float e=(idle+rest+hot*boost+wave*(.12+rest*2.2))*(lane<2?1.:.5); vec3 col=mix(base,vec3(1.),clamp(hot*.22,0.,.55)); col=mix(col,backColor,clamp(wave,0.,1.)*.7);
    c=vec4(col,min(e,2.2)); gl_PointSize=view.z*(lane<2?1.:.55)*(.05+.062*min(sqrt(e),1.4))/gl_Position.w; }`, POINT],
  // 고리 위 토큰: 이 층에서 그 토큰이 얼마나 바뀌었는지
  token: [COMMON + `uniform sampler2DArray N; uniform int slot; uniform int T[6]; out vec4 c;
  void main(){
    int t=gl_VertexID%${TOKENS}, k=gl_VertexID/${TOKENS}, lane=k%6, layer=k/6; float x=${X.first.toFixed(2)}+float(layer)*${X.gap.toFixed(2)};
    if(lane>=rows[slot]||t>=T[lane]){ gl_Position=vec4(9.,9.,9.,1.); gl_PointSize=0.; c=vec4(0.); return; }
    float d=age[slot]-at(x), n=texelFetch(N,ivec3(t,lane*12+layer,slot),0).r*255./110.;
    float a=6.2831853*(float(t)+.5)/float(T[lane])+1.5708, R=radius(lane)*1.06; vec2 m=middle(lane);
    gl_Position=VP*vec4(place(x,m.x+cos(a)*R,m.y+sin(a)*R),1.);
    float rest=front(slot,x)?.16+.5*level[lane]:0.; float e=(glow(d,8.)*1.3*amp[slot]+rest)*n*(lane<2?1.:.5);
    c=vec4(mix(tone(lane),vec3(1.),.25),min(e,3.)); gl_PointSize=view.z*(lane<2?1.:.6)*(.05+.05*min(n,2.))/gl_Position.w; }`, POINT],
  // attention: 앞 층의 토큰에서 다음 층의 토큰으로
  edge: [COMMON + `in vec4 link; in float weight; uniform int slot; uniform int T[6]; out vec4 c; out float side;
  void main(){
    int lane=int(link.x), layer=int(link.y); if(lane>=rows[slot]){ gl_Position=vec4(9.); return; }
    float x1=${X.first.toFixed(2)}+float(layer)*${X.gap.toFixed(2)}, x0=x1-${X.gap.toFixed(2)}, R=radius(lane)*1.06, n=float(T[lane]); vec2 m=middle(lane);
    float a0=6.2831853*(link.z+.5)/n+1.5708, a1=6.2831853*(link.w+.5)/n+1.5708;
    vec4 A=VP*vec4(place(x0,m.x+cos(a0)*R,m.y+sin(a0)*R),1.), B=VP*vec4(place(x1,m.x+cos(a1)*R,m.y+sin(a1)*R),1.);
    float q=float(gl_VertexID/2)/6.; side=float(gl_VertexID%2)*2.-1.; vec4 P=mix(A,B,q); vec2 dir=normalize((B.xy/B.w-A.xy/A.w)*view.xy+1e-5), nor=vec2(-dir.y,dir.x);
    float d=age[slot]-at(mix(x0,x1,q)), w=sqrt(weight);
    float rest=front(slot,mix(x0,x1,q))?w*(.03+.17*level[lane]+.12*steady):0.; float e=(glow(d,11.)*w*1.35*boost*amp[slot]+rest)*(lane<2?1.:.36);
    P.xy+=nor*side/view.xy*(view.z*.011/P.w+1.1+2.*glow(d,14.)*w)*P.w; gl_Position=P; c=vec4(mix(tone(lane),vec3(1.),glow(d,16.)*.45),min(e,2.6)); }`, FLAT],
  // 거르는 벽: 후보 줄마다 뉴런 128개
  wall: [COMMON + `uniform sampler2DArray H; uniform int slot, shown; uniform float keep[${FILTER_ROWS}]; out vec4 c;
  void main(){
    int u=gl_VertexID%128, r=gl_VertexID/128; float x=${X.wall.toFixed(2)};
    float v=texelFetch(H,ivec3(u,6+r,slot),0).r*255./90., d=age[slot]-at(x); float on=r<shown&&has[slot]>.5&&d>0.?1.:0.;
    float a=(float(${FILTER_ROWS}-1)*.5-float(r))*.3, b=(float(u%32)/31.-.5)*3.1; a+=(float(u/32)-1.5)*.045;
    gl_Position=VP*vec4(place(x,a,b),1.); float k=keep[r]; float fade=mix(exp(-d*6.),1.,k);
    float e=.022+on*fade*v*(glow(d,7.)*1.6+.22*k+.04); c=vec4(mix(WHITE*.8,MIX,k),min(e,2.4)); gl_PointSize=view.z*(.036+.03*min(e,1.))/gl_Position.w; }`, POINT],
  // 판정 렌즈의 점과, 점수로 모이는 빛줄기
  lens: [COMMON + `uniform sampler2DArray H; uniform int beams; out vec4 c; out float side;
  void main(){
    int id=beams==1?gl_InstanceID:gl_VertexID, u=id%128, lane=id/128; float x=${X.lens.toFixed(2)}, v=0., vv=0., bestSeq=-1., hot=0.;
    float q=beams==1?float(gl_VertexID/2)/4.:0., xq=mix(x,${X.out.toFixed(2)},q);
    for(int s=0;s<S;s++){ if(has[s]<.5||lane>=rows[s])continue; float d=age[s]-at(xq); if(d<0.)continue; float h=(texelFetch(H,ivec3(u,lane,s),0).r*255.-128.)/90.; hot+=glow(d,8.)*abs(h)*.7*amp[s]; if(seq[s]>bestSeq){ bestSeq=seq[s]; v=h; vv=level[lane]; } }
    float r=radius(lane)*.62*sqrt((float(u)+.5)/128.), t=float(u)*2.39996323; vec2 m=middle(lane); vec4 A=VP*vec4(place(x,m.x+cos(t)*r,m.y+sin(t)*r),1.);
    vec3 col=v<0.?vec3(.45,.5,.55):tone(lane); side=0.;
    if(beams==0){ gl_Position=A; float e=.02+abs(v)*(.35+.9*vv)+hot*1.6; c=vec4(mix(col,vec3(1.),min(hot,.4)),min(e,3.)); gl_PointSize=view.z*(lane<2?1.:.6)*(.05+.06*min(sqrt(e),1.4))/A.w; return; }
    vec4 B=VP*vec4(place(${X.out.toFixed(2)},m.x,m.y),1.), P=mix(A,B,q); vec2 dir=normalize((B.xy/B.w-A.xy/A.w)*view.xy+1e-5); side=float(gl_VertexID%2)*2.-1.;
    P.xy+=vec2(-dir.y,dir.x)*side/view.xy*(view.z*.009/P.w+1.)*P.w; gl_Position=P; c=vec4(col,min(abs(v)*(.04+.3*vv)+hot*.6,1.4)*(lane<2?1.:.6)); }`, null],
  // 글쇠에서 후보로 갈라지는 줄기
  wire: [COMMON + `in vec4 p0; in vec4 p1; in vec2 info; uniform int slot; out vec4 c; out float side; // x,a,b,줄 / x,a,b,세기
  vec3 on(float q){ float h=(p1.x-p0.x)*.55; vec3 a=p0.xyz,b=a+vec3(h,0,0),e=p1.xyz,d=e-vec3(h,0,0); float r=1.-q; return r*r*r*a+3.*r*r*q*b+3.*r*q*q*d+q*q*q*e; }
  void main(){
    float q=float(gl_VertexID/2)/20.; side=float(gl_VertexID%2)*2.-1.; vec3 w=on(q),w2=on(min(q+.02,1.)),w1=on(max(q-.02,0.)); vec4 P=VP*vec4(place(w.x,w.y,w.z),1.),A=VP*vec4(place(w1.x,w1.y,w1.z),1.),B=VP*vec4(place(w2.x,w2.y,w2.z),1.);
    vec2 dir=normalize((B.xy/B.w-A.xy/A.w)*view.xy+1e-5); float d=age[slot]-at(w.x); int lane=int(p0.w);
    float e=p1.w*(glow(d,7.)*2.2*boost*amp[slot]+(front(slot,w.x)?.22:0.)); P.xy+=vec2(-dir.y,dir.x)*side/view.xy*(view.z*.01/P.w+1.+2.*glow(d,14.))*P.w; gl_Position=P; c=vec4(lane>9?WHITE*.6:tone(lane),min(e,2.4)); }`, FLAT],
  ring: [COMMON + `out vec4 c; out float side; // 층의 테두리
  void main(){ int lane=gl_InstanceID%6, layer=gl_InstanceID/6; float x=layer<12?${X.first.toFixed(2)}+float(layer)*${X.gap.toFixed(2)}:${X.lens.toFixed(2)}, R=radius(lane)*(layer<12?1.06:.66); vec2 m=middle(lane);
    float a=float(gl_VertexID/2)/64.*6.2831853; side=0.; float w=(float(gl_VertexID%2)-.5)*.012; vec4 P=VP*vec4(place(x,m.x+cos(a)*(R+w),m.y+sin(a)*(R+w)),1.);
    float hot=0.; for(int s=0;s<S;s++) if(has[s]>.5&&lane<rows[s]) hot+=glow(age[s]-at(x),9.)*amp[s]; float wave=back>-90.?exp(-pow((x-back)*.9,2.))*backPower:0.;
    gl_Position=P; c=vec4(mix(tone(lane),backColor,min(wave,1.)*.6),(lane<2?.13:.055)+min(hot,1.6)*.5+wave*.6); }`, FLAT],
  plate: [COMMON + `out vec4 c; out float side; // 층마다 얇은 유리판
  void main(){ int lane=gl_InstanceID%6, layer=gl_InstanceID/6; float x=${X.first.toFixed(2)}+float(layer)*${X.gap.toFixed(2)}, R=radius(lane)*1.06; vec2 m=middle(lane);
    float a=float(gl_VertexID/2)/48.*6.2831853, q=float(gl_VertexID%2); side=0.; vec4 P=VP*vec4(place(x,m.x+cos(a)*R*q,m.y+sin(a)*R*q),1.); float hot=0., on=level[lane];
    for(int s=0;s<S;s++) if(has[s]>.5&&lane<rows[s]){ float d=age[s]-at(x); hot+=glow(d,10.)*amp[s];  }
    float wave=back>-90.?exp(-pow((x-back)*.8,2.))*backPower:0.;
    gl_Position=P; c=vec4(mix(tone(lane),backColor,min(wave,1.)*.6),(.008+.022*on+.02*steady+min(hot,1.5)*.12*boost+wave*.16)*(.12+.88*q*q)*(lane<2?1.:.4)); }`, FLAT],
  spark: [COMMON + `in vec4 from; in vec4 to; in vec4 tint; out vec4 c; // 위치·태어난 때 / 속도·수명
  void main(){ float d=view.w-from.w; if(d<0.||d>to.w){ gl_Position=vec4(9.); gl_PointSize=0.; c=vec4(0.); return; }
    float k=d/to.w, s=(1.-exp(-d*3.2))/3.2; gl_Position=VP*vec4(from.xyz+to.xyz*s+vec3(0,-.5*d*d,0),1.); c=vec4(tint.rgb,(1.-k)*(1.-k)*2.2); gl_PointSize=view.z*tint.a*(1.-k*.6)/gl_Position.w; }`, POINT],
  dust: [COMMON + `uniform float dustAt; out vec4 c; float h(float n){ return fract(sin(n*91.345)*47453.5); }
  void main(){ float i=float(gl_VertexID); vec3 p=vec3(h(i)-.5,h(i+.3)-.5,h(i+.7)-.5)*vec3(30.,18.,22.); p.x=mod(p.x+dustAt*h(i+.9)+15.,30.)-15.; gl_Position=VP*vec4(p,1.); c=vec4(.7,.8,.75,.05+.1*h(i+.5)); gl_PointSize=view.z*.035/max(gl_Position.w,.5); }`, POINT],
  // 글자와 불빛
  sprite: [COMMON + `in vec4 box; in vec4 uv; in vec4 tint; in float pen; out vec2 t; out vec4 c; flat out float kind;
  void main(){ vec2 q=vec2(gl_VertexID%2,gl_VertexID/2); vec4 P=VP*vec4(box.xyz,1.); float s=box.w*view.z; kind=uv.w<0.?1.:0.; vec2 off=kind>.5?(q-.5)*s:vec2(pen+q.x*uv.z/${CELL}.,q.y-.5)*s;
    P.xy+=off*2./view.xy; gl_Position=P; t=kind>.5?q*2.-1.:(uv.xy+vec2(q.x*uv.z,(1.-q.y)*${CELL}.))/${ATLAS}.; c=tint; }`, `#version 300 es
  precision highp float; in vec2 t; in vec4 c; flat in float kind; uniform sampler2D glyphs; out vec4 o;
  void main(){ float a; if(kind>.5){ float r=length(t); if(r>1.)discard; a=pow(1.-r,3.)*1.4+smoothstep(.16,.0,r)*1.5; } else a=texture(glyphs,t).r; o=vec4(c.rgb*a*c.a,1.); }`],
  // 캐릭터의 글쇠에서 모델로 올라가는 줄
  cord: [COMMON + `uniform vec3 A, C, D; uniform int mine, owner[S]; out vec4 c; out float side;
  vec3 on(float q){ return mix(mix(A,C,q),mix(C,D,q),q); }
  void main(){ float q=float(gl_VertexID/2)/28.; side=float(gl_VertexID%2)*2.-1.; vec4 P=VP*vec4(on(q),1.), a=VP*vec4(on(max(q-.02,0.)),1.), b=VP*vec4(on(min(q+.02,1.)),1.); vec2 dir=normalize((b.xy/b.w-a.xy/a.w)*view.xy+1e-5);
    float hot=0.; for(int s=0;s<S;s++) if(seq[s]>0.&&(owner[s]==mine||owner[s]==2)) hot+=exp(-pow((age[s]*11.-q)*3.2,2.))*max(amp[s],.15);
    P.xy+=vec2(-dir.y,dir.x)*side/view.xy*(view.z*.016/P.w+1.2+hot*3.)*P.w; gl_Position=P; c=vec4(mix(tone(1-mine),vec3(1.),min(hot,1.)*.5),.13+.2*steady+hot*1.7); }`, FLAT],
  shock: [COMMON + `uniform vec4 ring; uniform float dim; uniform vec3 tint; uniform float amount; out vec4 c; out float side; // 정해질 때 퍼지는 고리
  void main(){ float a=float(gl_VertexID/2)/96.*6.2831853; side=float(gl_VertexID%2)*2.-1.; float r=ring.w+side*dim; gl_Position=VP*vec4(place(ring.x,ring.y+cos(a)*r,sin(a)*r),1.); c=vec4(tint,amount); }`, FLAT],
};
SHADERS.lens[1] = FLAT;
const QUAD = `#version 300 es
out vec2 t; void main(){ t=vec2(gl_VertexID%2,gl_VertexID/2)*2.; gl_Position=vec4(t*2.-1.,0,1); }`;
const HEAD = `#version 300 es
precision highp float; in vec2 t; out vec4 o; uniform sampler2D a; uniform vec2 px; `;
const DOWN = HEAD + `uniform float cut; vec3 at(vec2 q){ vec4 v=texture(a,q); return v.rgb*(cut>0.?1.-.9*min(v.a,1.):1.); } // 캐릭터(알파)는 거의 번지지 않아 검은색이 뜨지 않습니다.
void main(){ vec3 s=at(t)*4.+at(t+px)+at(t-px)+at(t+px*vec2(1,-1))+at(t+px*vec2(-1,1)); s/=8.; float m=max(s.r,max(s.g,s.b)); o=vec4(s*(cut>0.?smoothstep(cut*.35,cut,m):1.),1); }`;
const UP = HEAD + `void main(){ vec3 s=vec3(0); s+=texture(a,t+px*vec2(-1,0)).rgb+texture(a,t+px*vec2(1,0)).rgb+texture(a,t+px*vec2(0,1)).rgb+texture(a,t+px*vec2(0,-1)).rgb; s+=texture(a,t).rgb*2.; o=vec4(s/6.,1); }`;
const FINAL = HEAD + `uniform sampler2D b; uniform float bloom,shift; void main(){ vec2 d=(t-.5)*shift; vec3 s=vec3(texture(a,t+d).r,texture(a,t).g,texture(a,t-d).b), g=texture(b,t).rgb; vec3 h=s+g*bloom; h=1.-exp(-h*1.25); float v=smoothstep(1.25,.35,length(t-.5)); h=h*mix(.72,1.,v)+vec3(.018,.02,.017)*v; h+=(fract(sin(dot(gl_FragCoord.xy,vec2(12.98,78.23)))*43758.5)-.5)/255.; o=vec4(h,1); }`;

const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v)), mixv = (a, b, k) => a + (b - a) * k, ease = (dt, k) => 1 - Math.exp(-dt * k);
const mul = (a, b) => { const o = new Float32Array(16); for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) for (let k = 0; k < 4; k++) o[c * 4 + r] += a[k * 4 + r] * b[c * 4 + k]; return o; };

export class Scene {
  // 셰이더와 캐릭터를 준비합니다. 기다리는 동안 화면을 막지 않습니다.
  static async load(canvas, options) {
    const s = new Scene(canvas, options), pack = Actors.load(), fast = s.gl.getExtension('KHR_parallel_shader_compile'), list = Object.values(s.programs);
    if (fast) while (!list.every(({ p }) => s.gl.getProgramParameter(p, fast.COMPLETION_STATUS_KHR))) await new Promise((done) => setTimeout(done, 8));
    for (const name in s.programs) s.programs[name] = s.link(s.programs[name]);
    s.build(); s.actors = new Actors(s, await pack); return s;
  }
  constructor(canvas, { reduced = false, touch = false } = {}) {
    this.canvas = canvas; this.reduced = reduced; this.touch = touch;
    const gl = this.gl = canvas.getContext('webgl2', { antialias: false, alpha: false, powerPreference: 'high-performance' });
    if (!gl) throw new Error('webgl2');
    this.half = !!gl.getExtension('EXT_color_buffer_float') || !!gl.getExtension('EXT_color_buffer_half_float'); gl.getExtension('OES_texture_float_linear');
    const sources = { ...SHADERS, ...ACTORS, lensPoint: [SHADERS.lens[0], POINT], down: [QUAD, DOWN], up: [QUAD, UP], final: [QUAD, FINAL] };
    this.programs = Object.fromEntries(Object.entries(sources).map(([name, [v, f]]) => [name, this.compile(v, f)]));
  }
  build() {
    const gl = this.gl; this.shared = new Float32Array(176); this.sharedInt = new Int32Array(this.shared.buffer); this.block = gl.createBuffer(); gl.bindBuffer(gl.UNIFORM_BUFFER, this.block); gl.bufferData(gl.UNIFORM_BUFFER, 704, gl.DYNAMIC_DRAW); gl.bindBufferBase(gl.UNIFORM_BUFFER, 0, this.block);
    this.empty = gl.createVertexArray();
    this.Z = this.array(WIDTH, LAYERS * LANES); this.N = this.array(TOKENS, LAYERS * LANES); this.H = this.array(128, 6 + FILTER_ROWS);
    this.edgeCount = LAYERS * LANES * EDGES; this.wireMax = 96;
    this.edges = this.mesh('edge', [['link', 4, 0, true], ['weight', 1, 4, true]], 8, this.edgeCount * SLOTS);
    this.wires = this.mesh('wire', [['p0', 4, 0], ['p1', 4, 16]], 32, this.wireMax * SLOTS);
    this.sparks = this.mesh('spark', [['from', 4, 0], ['to', 4, 16], ['tint', 4, 32]], 48, SPARKS, 0);
    this.sprites = this.mesh('sprite', [['box', 4, 0], ['uv', 4, 16], ['tint', 4, 32], ['pen', 1, 48]], 52, SPRITES);
    this.spriteData = new Float32Array(SPRITES * 13); this.sprite = 0; this.sparkAt = 0;
    this.glyphs = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, this.glyphs); gl.texStorage2D(gl.TEXTURE_2D, 3, gl.R8, ATLAS, ATLAS); for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    const paper = document.createElement('canvas'); paper.width = paper.height = CELL; this.ink = paper.getContext('2d', { willReadFrequently: true }); this.letters = new Map(); this.cell = 0;
    this.slots = Array.from({ length: SLOTS }, () => ({ age: 99, seq: 0, data: null, wires: 0, lead: new Float32Array(6), T: new Int32Array(6) }));
    this.serial = 0; this.time = 0; this.energy = 0; this.newest = 0; this.settled = null; this.step = 0; this.late = 0; this.fine = 0; this.raised = false; this.fps = 60; this.idle = 0; this.sparkEnd = 0;
    this.words = { k: this.spring(), e: this.spring(), m: this.spring() }; this.back = -99; this.backPower = 0; this.backColor = LIME; this.shocks = []; this.kick = 0; this.yaw = 0; this.pointer = [0, 0]; this.look = [0, 0]; this.level = new Float32Array(6); this.owner = new Int32Array(SLOTS); this.steady = 0; this.rush = -9999;
  }
  spring() { return { v: 0, x: 0, goal: 0 }; }
  compile(v, f) {
    const gl = this.gl, p = gl.createProgram(), shaders = [[gl.VERTEX_SHADER, v], [gl.FRAGMENT_SHADER, f]].map(([type, source]) => { const s = gl.createShader(type); gl.shaderSource(s, source); gl.compileShader(s); gl.attachShader(p, s); return s; });
    gl.linkProgram(p); return { p, shaders };
  }
  link({ p, shaders }) {
    const gl = this.gl; if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error([gl.getProgramInfoLog(p), ...shaders.map((s) => gl.getShaderInfoLog(s))].join('\n'));
    const u = {}; for (let i = 0, n = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS); i < n; i++) { const name = gl.getActiveUniform(p, i).name.replace('[0]', ''); u[name] = gl.getUniformLocation(p, name); }
    const at = gl.getUniformBlockIndex(p, 'Common'); if (at !== gl.INVALID_INDEX) gl.uniformBlockBinding(p, at, 0);
    return { p, u };
  }
  texture(format, w, h, layout, type, filter) {
    const gl = this.gl, t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, t); gl.texImage2D(gl.TEXTURE_2D, 0, format, w, h, 0, layout, type, null);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, filter], [gl.TEXTURE_MAG_FILTER, filter], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    return t;
  }
  array(w, h) {
    const gl = this.gl, t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D_ARRAY, t); gl.texStorage3D(gl.TEXTURE_2D_ARRAY, 1, gl.R8, w, h, SLOTS);
    gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MIN_FILTER, gl.NEAREST); gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    return { t, w, h };
  }
  fill(a, slot, y, w, h, data) { const gl = this.gl; gl.bindTexture(gl.TEXTURE_2D_ARRAY, a.t); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1); gl.texSubImage3D(gl.TEXTURE_2D_ARRAY, 0, 0, y, slot, w, h, 1, gl.RED, gl.UNSIGNED_BYTE, data); }
  mesh(name, attributes, stride, count, divisor = 1) {
    const gl = this.gl, { p } = this.programs[name], vao = gl.createVertexArray(), buffer = gl.createBuffer(); gl.bindVertexArray(vao); gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, stride * count, gl.DYNAMIC_DRAW);
    const where = attributes.map(([n, size, offset, bytes]) => { const at = gl.getAttribLocation(p, n); if (at >= 0) { gl.enableVertexAttribArray(at); gl.vertexAttribDivisor(at, divisor); } return { at, size, offset, bytes, weight: n === 'weight' }; });
    const aim = (first) => { gl.bindBuffer(gl.ARRAY_BUFFER, buffer); for (const a of where) if (a.at >= 0) gl.vertexAttribPointer(a.at, a.size, a.bytes ? gl.UNSIGNED_BYTE : gl.FLOAT, a.weight, stride, first * stride + a.offset); };
    aim(0); return { vao, buffer, aim, stride };
  }

  /* 사건 */
  press(id, key, jamo, erased) { // erased: 지워서 다시 읽는 글자. 캐릭터는 뛰지 않습니다.
    const n = this.newest = this.serial % SLOTS, s = this.slots[n]; this.serial++;
    Object.assign(s, { id, seq: this.serial, age: 0, data: null, wires: 0, key, jamo, fresh: true, arrived: false, skipped: false, locked: null, held: 0, amp: this.flash() ? 1 : DIM });
    s.owner = this.owner[n] = erased ? 0 : key === ' ' ? (this.actors.press(key, '', this.energy), 2) : this.actors.press(key, jamo, this.energy); s.from = key === ' ' || erased ? null : this.actors.spot(s.owner, 3); if (s.from && !this.reduced) this.burst(this.actors.spot(s.owner, 2), 8 + 10 * this.energy | 0, 3.2, s.owner ? WHITE : LIME, .45);
    this.energy = Math.min(1, this.energy + .16); this.kick = Math.min(1, this.kick + .22);
    const p = this.place(X.input, 0, 0), many = this.reduced ? 0 : 10 + 26 * this.energy | 0;
    this.burst(p, many, 2.4, jamo ? LIME : WHITE, .5, [this.upright ? 0 : 3, this.upright ? 3 : 0, 0]);
  }
  // 큰 빛은 1초에 두 번까지만. 그보다 빠르면 깜박이지 않고 전체가 밝게 차오릅니다(steady).
  flash() { const t = performance.now(); this.lit = (this.lit || []).filter((x) => t - x < 1150); if (this.lit.length >= 2) { this.rush = t; return false; } this.lit.push(t); return true; }
  data(id, r) {
    const n = this.slots.findIndex((s) => s.id === id && s.seq); if (n < 0) return;
    const s = this.slots[n], gl = this.gl, rows = r.kept.length; s.data = r;
    this.fill(this.Z, n, 0, WIDTH, rows * LAYERS, r.z);
    if (r.wide <= TOKENS) this.fill(this.N, n, 0, r.wide, rows * LAYERS, r.n);
    this.fill(this.H, n, 0, 128, rows, r.h); if (r.shown.length) this.fill(this.H, n, 6, 128, r.shown.length, r.p);
    s.T.fill(0); r.T.forEach((t, k) => { s.T[k] = t; });
    const e = new Uint8Array(rows * LAYERS * EDGES * 8);
    for (let k = 0, i = 0; k < rows; k++) for (let l = 0; l < LAYERS; l++) for (let j = 0; j < EDGES; j++, i++) { const o = i * 8, q = i * 3; e[o] = k; e[o + 1] = l; e[o + 2] = r.e[q]; e[o + 3] = r.e[q + 1]; e[o + 4] = r.e[q + 2]; }
    gl.bindBuffer(gl.ARRAY_BUFFER, this.edges.buffer); gl.bufferSubData(gl.ARRAY_BUFFER, n * this.edgeCount * 8, e); s.edges = rows * LAYERS * EDGES;
    const top = Math.max(...r.kept.map((i) => r.probabilities[i])); s.lead.fill(0); r.kept.forEach((i, k) => { s.lead[k] = i === r.index ? 1 : Math.sqrt(r.probabilities[i] / Math.max(top, 1e-6)) * .35; });
    this.wire(n, r);
    s.mixed = r.kept.slice(2).sort((a, b) => r.scores[b] - r.scores[a])[0];
  }
  wire(n, r) { // 글쇠 하나가 줄기 하나. 한글·영어 후보는 벽을 거치지 않고 바로 들어갑니다.
    const w = [], start = X.first - X.gap, count = Math.min(r.raw.length, 14);
    for (const lane of [0, 1]) for (let i = 0; i < count; i++) { const a = (i + .5) / count * Math.PI * 2 + Math.PI / 2, y = lane ? 1.95 : -1.95; w.push(X.input, 0, 0, lane, start, y + Math.cos(a) * 1.59, Math.sin(a) * 1.59, .55); }
    r.shown.forEach((i, row) => {
      const y = ((FILTER_ROWS - 1) / 2 - row) * .3, k = r.kept.indexOf(i);
      w.push(X.input, 0, 0, k > 0 ? k : 10, X.wall, y, 0, k > 0 ? .6 : .3);
      if (k > 0) w.push(X.wall, y, 0, k, start, 0, (k - 2 - 1.5) * 1.02, .8);
    });
    const data = new Float32Array(w.slice(0, this.wireMax * 8)), gl = this.gl; this.slots[n].wires = data.length / 8;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.wires.buffer); gl.bufferSubData(gl.ARRAY_BUFFER, n * this.wireMax * 32, data);
  }
  letter(ch) { // 글자마다 한 번만 그려 두고 다시 씁니다.
    const found = this.letters.get(ch); if (found) return found;
    const c = this.ink, gl = this.gl, per = ATLAS / CELL | 0, n = this.cell++ % (per * per), x = n % per * CELL, y = (n / per | 0) * CELL; for (const [k, v] of this.letters) if (v.n === n) { this.letters.delete(k); break; }
    c.font = '700 68px "Hannyeong KR", "Apple SD Gothic Neo", sans-serif'; c.textBaseline = 'middle'; c.fillStyle = '#000'; c.fillRect(0, 0, CELL, CELL); c.fillStyle = '#fff'; c.fillText(ch, 12, CELL / 2 + 1);
    const wide = Math.min(c.measureText(ch).width, CELL - 14), from = c.getImageData(0, 0, CELL, CELL).data; let size = CELL, level = new Uint8Array(size * size); for (let i = 0; i < level.length; i++) level[i] = from[i * 4];
    gl.bindTexture(gl.TEXTURE_2D, this.glyphs); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    for (let m = 0; m < 3; m++) { gl.texSubImage2D(gl.TEXTURE_2D, m, x >> m, y >> m, size, size, gl.RED, gl.UNSIGNED_BYTE, level); const h = size >> 1, next = new Uint8Array(h * h); for (let j = 0; j < h; j++) for (let i = 0; i < h; i++) { const o = j * 2 * size + i * 2; next[j * h + i] = (level[o] + level[o + 1] + level[o + size] + level[o + size + 1]) >> 2; } level = next; size = h; }
    const made = { n, x, y, wide }; this.letters.set(ch, made); return made;
  }
  async warm() { // 처음 칠 때 끊기지 않도록 글자와 모든 그림을 한 번 안 보이게 그려 둡니다.
    let n0 = 0; for (const ch of 'abcdefghijklmnopqrstuvwxyzㄱㄴㄷㄹㅁㅂㅅㅇㅈㅊㅋㅌㅍㅎㄲㄸㅃㅆㅉㅏㅑㅓㅕㅗㅛㅜㅠㅡㅣㅐㅔㅒㅖ') { this.letter(ch); if (++n0 % 8 === 0) await new Promise((done) => setTimeout(done, 0)); }
    this.frameCamera(); const kept = [0, 1, 2], n = kept.length, list = ['a', 'b', 'c'];
    this.press('warm', 'a', 'ㅁ'); this.data('warm', { raw: 'a', index: 1, kept, shown: [2], list, scores: [0, 1, 0], probabilities: [.1, .8, .1], T: [9, 9, 9], wide: 9, z: new Uint8Array(n * LAYERS * WIDTH), e: new Uint8Array(n * LAYERS * EDGES * 3), n: new Uint8Array(n * LAYERS * 9), h: new Uint8Array(n * 128), p: new Uint8Array(128) });
    this.celebrate('k'); this.slots[0].age = 1; this.frame(.02); this.gl.clearColor(0, 0, 0, 1); this.gl.clear(this.gl.COLOR_BUFFER_BIT);
    this.clear(); Object.assign(this, { serial: 0, sparkAt: 0, back: -99, shocks: [], kick: 0, energy: 0, lit: [], rush: -9999, steady: 0, fps: 60, sparkEnd: 0, late: 0 }); Object.assign(this.actors, { rest: 0, since: 9 }); for (const a of this.actors.both) Object.assign(a, { key: '', jamo: '', fly: false, jump: -1, y: 0, vy: 0, sq: 1, sv: 0, cap: 0, cv: 0, roll: 0, light: 0, happy: 9 }); this.actors.lead = null; for (const w of Object.values(this.words)) w.x = w.v = 0;
    this.time += 3; // 남은 불티가 보이지 않게
  }
  skip(id) { const s = this.slots.find((q) => q.id === id && q.seq); if (s) s.skipped = true; } // 계산을 건너뛴 글쇠
  lock(id, korean) { const s = this.slots.find((q) => q.id === id && q.seq); if (s) s.locked = korean; }
  celebrate(lane) {
    const color = lane === 'e' ? WHITE : lane === 'k' ? LIME : MIX, a = lane === 'k' ? 1.95 : lane === 'e' ? -1.95 : 0, p = this.place(X.out + .3, a, 0);
    const gentle = this.flash() ? 1 : .15;
    this.onWord?.(lane); this.actors.celebrate(lane, this.energy); this.back = X.out + 1; this.backPower = (this.reduced ? .35 : 1) * gentle; this.backColor = color;
    this.shocks.push({ a, t: 0, color, power: gentle }); if (this.shocks.length > 4) this.shocks.shift();
    if (!this.reduced) { this.burst(p, 260 + 260 * this.energy | 0, 11, color, 1.3); for (let l = 0; l < LAYERS; l += 2) this.burst(this.place(X.first + l * X.gap, a, 0), 26, 4.5, color, 1); this.kick = Math.min(2.2, this.kick + 1.3); this.words[lane].v += 9; }
  }
  clear() { for (const s of this.slots) { s.seq = 0; s.data = null; s.id = null; s.age = 99; } for (const w of Object.values(this.words)) w.goal = 0; this.settled = null; }
  burst(p, count, force, color, life, bias = [0, 0, 0]) {
    if (!count) return; const gl = this.gl, d = new Float32Array(count * 12);
    for (let i = 0; i < count; i++) {
      const u = Math.random() * 2 - 1, a = Math.random() * 6.283, r = Math.sqrt(1 - u * u), f = force * (.25 + Math.random() ** 2), white = Math.random() * .5;
      d.set([p[0], p[1], p[2], this.time + Math.random() * .03, r * Math.cos(a) * f + bias[0], u * f + bias[1], r * Math.sin(a) * f + bias[2], life * (.4 + Math.random() * .8), ...color.map((c) => mixv(c, 1, white)), .035 + Math.random() * .06], i * 12);
    }
    const first = Math.min(count, SPARKS - this.sparkAt); gl.bindBuffer(gl.ARRAY_BUFFER, this.sparks.buffer);
    gl.bufferSubData(gl.ARRAY_BUFFER, this.sparkAt * 48, d.subarray(0, first * 12)); if (first < count) gl.bufferSubData(gl.ARRAY_BUFFER, 0, d.subarray(first * 12));
    this.sparkAt = (this.sparkAt + count) % SPARKS; this.sparkEnd = Math.max(this.sparkEnd, this.time + life * 1.2);
  }

  /* 화면 크기와 카메라 */
  place(x, a, b) { return this.upright ? [-a, x * this.axis, b] : [x * this.axis, a, b]; }
  resize(w, h, inset) {
    this.css = [w, h]; this.inset = inset; const dpr = Math.min(devicePixelRatio || 1, 2, Math.sqrt(AREA[Math.min(3, this.step + (this.touch ? 1 : 0))] / (w * h))), W = Math.max(2, Math.round(w * dpr)), H = Math.max(2, Math.round(h * dpr)), gl = this.gl;
    this.upright = (w / (h - inset.top - inset.bottom)) < 1.2; this.axis = this.upright ? .46 : 1; this.fit = null;
    if (this.canvas.width === W && this.canvas.height === H && this.targets) return;
    this.canvas.width = W; this.canvas.height = H; for (const t of this.targets || []) { gl.deleteTexture(t.t); gl.deleteFramebuffer(t.f); }
    const make = (tw, th) => { const t = this.half ? this.texture(gl.RGBA16F, tw, th, gl.RGBA, gl.HALF_FLOAT, gl.LINEAR) : this.texture(gl.RGBA8, tw, th, gl.RGBA, gl.UNSIGNED_BYTE, gl.LINEAR), f = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, f); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t, 0); return { t, f, w: tw, h: th }; };
    this.targets = [make(W, H)]; for (let i = 0, a = W >> 1, b = H >> 1; i < 6 && a > 6 && b > 6; i++, a >>= 1, b >>= 1) this.targets.push(make(a, b));
  }
  matrix(yaw, pitch, distance) {
    const [w, h] = this.css, f = 1 / Math.tan(FOV), cy = Math.cos(yaw), sy = Math.sin(yaw), cp = Math.cos(pitch), sp = Math.sin(pitch), c = this.center || [0, 0, 0];
    const back = [sy * cp, sp, cy * cp], right = [cy, 0, -sy], up = [-sy * sp, cp, -cy * sp], eye = back.map((v, i) => c[i] + v * distance), dot = (v) => -(v[0] * eye[0] + v[1] * eye[1] + v[2] * eye[2]);
    const V = new Float32Array([right[0], up[0], back[0], 0, right[1], up[1], back[1], 0, right[2], up[2], back[2], 0, dot(right), dot(up), dot(back), 1]);
    const P = new Float32Array([f * h / w, 0, 0, 0, 0, f, 0, 0, 0, 0, -1, -1, 0, 0, -.2, 0]), o = this.shift || [0, 0];
    P[8] = -o[0]; P[9] = -o[1]; return mul(P, V);
  }
  frameCamera() { // 모델이 남은 자리에 꽉 차도록 거리와 가운데를 찾습니다.
    const [w, h] = this.css, { top, bottom, side } = this.inset, box = [];
    for (const x of [X.first, X.lens]) for (const a of [-3.5, 3.5]) for (const b of [-1.5, 1.5]) box.push(this.place(x, a, b)); box.push(this.place(X.input - .8, 0, 0), this.place(X.text + (this.upright ? 4.6 : 3.5), 0, 0)); if (!this.upright) box.push(this.place(X.wall - 2.3, 0, 1.62));
    const yaw = this.upright ? 0 : .52, pitch = this.upright ? .3 : .12; this.shift = [0, 0]; this.center = this.place(-.2, 0, 0); let distance = 8;
    const area = [side * 2 / w - 1, 1 - side * 2 / w, bottom * 2 / h - 1, 1 - top * 2 / h];
    for (let i = 0; i < 90; i++) {
      const M = this.matrix(yaw, pitch, distance), q = box.map((p) => { const c = [0, 1, 3].map((r) => M[r] * p[0] + M[4 + r] * p[1] + M[8 + r] * p[2] + M[12 + r]); return [c[0] / c[2], c[1] / c[2], c[2]]; });
      if (q.some((c) => c[2] < 1)) { distance *= 1.1; continue; }
      const x0 = Math.min(...q.map((c) => c[0])), x1 = Math.max(...q.map((c) => c[0])), y0 = Math.min(...q.map((c) => c[1])), y1 = Math.max(...q.map((c) => c[1]));
      if (x1 - x0 <= area[1] - area[0] && y1 - y0 <= area[3] - area[2]) { this.shift = [(area[0] + area[1] - x0 - x1) / 2, (area[2] + area[3] - y0 - y1) / 2]; break; }
      distance *= 1.04;
    }
    this.fit = { yaw, pitch, distance }; this.VP = this.matrix(yaw, pitch, distance);
    const cy = Math.cos(yaw), sy = Math.sin(yaw), cp = Math.cos(pitch), sp = Math.sin(pitch), back = [sy * cp, sp, cy * cp], c = this.center;
    this.actors.samples = this.step > 1 ? 2 : 4; this.actors.place(this.inset.actors, { right: [cy, 0, -sy], up: [-sy * sp, cp, -cy * sp], back, eye: back.map((v, i) => c[i] + v * distance), focal: 1 / Math.tan(FOV), shift: this.shift, w, h, distance });
    const main = this.targets[0]; this.actors.frameBox(this.VP, main.w, main.h, 34 * main.w / w);
  }
  get quality() { return [1, .8, .6, .4][this.step]; }
  // 다음 장을 얼마나 빨리 그려야 하는지(초당 장수). 움직일 것이 없으면 아주 천천히, 움직임을 줄였으면 멈춥니다.
  get pace() { const busy = this.idle < .25; return busy ? 60 : this.reduced ? 0 : this.actors.rest < 14 ? 15 : 10; }
  project(x, a = 0, b = 0) { const M = this.VP, p = this.place(x, a, b), c = [0, 1, 3].map((r) => M[r] * p[0] + M[4 + r] * p[1] + M[8 + r] * p[2] + M[12 + r]); return [(c[0] / c[2] * .5 + .5) * this.css[0], (.5 - c[1] / c[2] * .5) * this.css[1]]; }
  pick(px, py) { // 가리킨 곳에서 가장 가까운 층
    let best = -1, least = Infinity;
    STAGES.forEach((s, i) => { for (const a of [-1.95, 0, 1.95]) { const p = this.project(s.x, a), q = this.project(s.x, a + 1.4), r = Math.max(26, Math.hypot(p[0] - q[0], p[1] - q[1])), d = Math.hypot(px - p[0], py - p[1]); if (d < r && d < least) { least = d; best = i; } } });
    return best;
  }

  frame(dt) {
    const real = dt, paced = this.idle >= .25; dt = Math.min(dt, paced ? .12 : .05); this.time += dt; if (!this.targets) return;
    if (!this.fit) this.frameCamera();
    // 느린 기기에서는 해상도와 효과를 단계마다 줄입니다. 한동안 매끄러우면 한 번만 되돌립니다.
    if (!paced && real < .25) {
      this.fps = mixv(this.fps, 1 / Math.max(real, .001), .04); const slow = real > .0215; this.late = Math.max(0, this.late + (slow ? real : -real * .3)); this.fine = slow ? 0 : this.fine + real;
      const to = this.late > .7 && this.step < 3 ? this.step + 1 : this.fine > 12 && this.step && !this.raised ? this.step - 1 : this.step;
      if (to !== this.step) { if (to < this.step) this.raised = true; this.step = to; this.late = this.fine = 0; this.resize(this.css[0], this.css[1], this.inset); this.frameCamera(); }
    }
    let current = null;
    for (const s of this.slots) {
      if (!s.seq) continue; const next = s.age + dt;
      if (!s.data && !s.skipped && next > GATE) { s.age = Math.max(s.age, Math.min(next, GATE)); s.held += dt; } else s.age = next;
      if (s.data && s.age >= ARRIVE && !s.arrived) { s.arrived = true; if (!this.settled || s.seq > this.settled.seq || !this.settled.seq) this.settled = s; const lane = s.data.index === 0 ? 'e' : s.data.index === 1 ? 'k' : 'm'; if (s.locked !== null) this.celebrate(s.locked); else this.actors.answer(lane); if (s.locked === null && !this.reduced) { this.burst(this.place(X.out, lane === 'k' ? 1.95 : lane === 'e' ? -1.95 : 0, 0), 26, 3.2, lane === 'e' ? WHITE : LIME, .6); this.words[lane].v += 3.5; } }
      if (s.data && (!current || s.seq > current.seq)) current = s;
    }
    const S = this.settled?.seq ? this.settled : null, W = this.words;
    if (S?.data) { const p = S.data.probabilities, i = S.data.index, share = (v, on) => on ? 1 : .34 + .5 * Math.sqrt(v); W.e.goal = share(p[0], i === 0); W.k.goal = share(p[1], i === 1); W.m.goal = S.mixed === undefined ? 0 : i > 1 ? 1 : p[S.mixed] > .02 ? share(p[S.mixed]) * .7 : 0; if (i > 1) { W.e.goal *= .8; W.k.goal *= .8; } } else for (const w of Object.values(W)) w.goal = 0;
    for (const w of Object.values(W)) for (let i = 0; i < 4; i++) { w.v += ((w.goal - w.x) * 260 - w.v * 17) * dt / 4; w.x += w.v * dt / 4; }
    for (let k = 0; k < 6; k++) this.level[k] += ((S?.data ? S.lead[k] : 0) - this.level[k]) * ease(dt, 9);
    this.energy *= Math.exp(-dt * .75); { const on = performance.now() - this.rush < 700; this.steady += ((on ? 1 : 0) - this.steady) * ease(dt, on ? 3 : 1.4); } this.kick *= Math.exp(-dt * 5);
    if (this.back > -90) { this.back -= dt * 34; if (this.back < X.input - 4) this.back = -99; }
    this.look[0] += (this.pointer[0] - this.look[0]) * ease(dt, 3); this.look[1] += (this.pointer[1] - this.look[1]) * ease(dt, 3);
    this.actors.update(dt, { energy: this.energy, pointer: this.look, upright: this.upright, reduced: this.reduced });
    const moving = this.slots.some((s) => s.seq && s.age < ARRIVE + 1.6) || this.energy > .03 || this.back > -90 || this.shocks.length || this.time < this.sparkEnd || this.steady > .02 || Math.abs(this.pointer[0] - this.look[0]) + Math.abs(this.pointer[1] - this.look[1]) > .02 || !this.actors.calm; this.idle = moving ? 0 : this.idle + dt;
    const still = this.reduced ? 0 : 1, f = this.fit, sway = still * (.035 * Math.sin(this.time * .33) + this.look[0] * .1);
    const VP = this.VP = this.matrix(f.yaw + sway + still * this.energy * .05, f.pitch + still * (.02 * Math.sin(this.time * .27) - this.look[1] * .05), f.distance * (1 - still * (.02 * this.energy + .018 * this.kick)));

    /* 그리기 */
    const gl = this.gl, T = this.targets, main = T[0]; gl.bindFramebuffer(gl.FRAMEBUFFER, main.f); gl.viewport(0, 0, main.w, main.h); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT); gl.colorMask(true, true, true, false); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE); gl.disable(gl.DEPTH_TEST);
    const scale = main.h / Math.tan(FOV) / 2, newest = current ? this.slots.indexOf(current) : -1, C = this.shared, I = this.sharedInt;
    C.set(VP); C.set([main.w, main.h, scale, this.time], 16); this.slots.forEach((s, i) => { C[20 + i * 4] = s.seq ? s.age : -9; C[44 + i * 4] = +!!s.data; C[68 + i * 4] = s.seq; C[92 + i * 4] = s.amp ?? 1; C[116 + i * 4] = this.level[i]; I[140 + i * 4] = s.data?.kept.length || 0; });
    C.set(this.backColor, 164); C.set([+this.upright, this.axis, this.back, this.backPower, 1 - still, 1 + .7 * this.energy * still, this.steady], 167); I[174] = newest; gl.bindBuffer(gl.UNIFORM_BUFFER, this.block); gl.bufferSubData(gl.UNIFORM_BUFFER, 0, C);
    const use = (name) => { const { p, u } = this.programs[name]; gl.useProgram(p); return u; };
    const tex = (u, name, t, kind = gl.TEXTURE_2D_ARRAY) => { gl.activeTexture(gl.TEXTURE0); gl.bindTexture(kind, t); gl.uniform1i(u[name], 0); };
    gl.bindVertexArray(this.empty);
    this.drift = (this.drift || 0) + dt * (.2 + 7 * this.energy ** 2); if (still && this.step < 2) { gl.uniform1f(use('dust').dustAt, this.drift); gl.drawArrays(gl.POINTS, 0, 260); }
    use('plate'); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 98, 72);
    use('ring'); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 130, 78);
    let u = use('neuron'); tex(u, 'Z', this.Z.t); gl.drawArrays(gl.POINTS, 0, LAYERS * LANES * WIDTH);
    u = use('lensPoint'); tex(u, 'H', this.H.t); gl.uniform1i(u.beams, 0); gl.drawArrays(gl.POINTS, 0, 128 * LANES);
    u = use('lens'); tex(u, 'H', this.H.t); gl.uniform1i(u.beams, 1); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 10, 128 * LANES);
    u = use('wall'); tex(u, 'H', this.H.t); gl.uniform1i(u.slot, Math.max(0, newest)); gl.uniform1i(u.shown, current?.data.shown.length || 0); gl.uniform1fv(u.keep, Array.from({ length: FILTER_ROWS }, (_, i) => +!!current?.data.kept.includes(current.data.shown[i]))); gl.drawArrays(gl.POINTS, 0, FILTER_ROWS * 128);
    this.slots.forEach((s, i) => {
      if (!s.data || (i !== newest && s.age > ARRIVE + .8 && current.age > ARRIVE) || (this.step > 2 && i !== newest)) return;
      gl.bindVertexArray(this.empty); u = use('token'); tex(u, 'N', this.N.t); gl.uniform1i(u.slot, i); gl.uniform1iv(u.T, s.T); gl.drawArrays(gl.POINTS, 0, LAYERS * LANES * TOKENS);
      gl.bindVertexArray(this.edges.vao); this.edges.aim(i * this.edgeCount); u = use('edge'); gl.uniform1i(u.slot, i); gl.uniform1iv(u.T, s.T); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 14, s.edges);
      gl.bindVertexArray(this.wires.vao); this.wires.aim(i * this.wireMax); u = use('wire'); gl.uniform1i(u.slot, i); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 42, s.wires);
    });
    gl.bindVertexArray(this.empty); u = use('cord'); gl.uniform1iv(u.owner, this.owner); for (const i of [0, 1]) { const a = this.actors.spot(i, 1.2), d = this.place(X.input, 0, 0), c = this.actors.world(this.actors.both[i].x * (this.upright ? 1 : i ? .2 : 1.9), this.upright ? 3.5 : i ? 11 : 6, -4); gl.uniform1i(u.mine, i); gl.uniform3fv(u.A, a); gl.uniform3fv(u.C, c); gl.uniform3fv(u.D, d); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 58); }
    this.actors.draw(VP, [LIME, WHITE], (ch) => { if (!ch) return [0, 0, 0, 0]; const g = this.letter(ch); return [g.x, g.y, g.wide, 1]; }, this.upright ? [0, .95, -.3] : [.8, .55, -.25]);
    if (this.time < this.sparkEnd) { gl.bindVertexArray(this.sparks.vao); use('spark'); gl.drawArrays(gl.POINTS, 0, SPARKS); }
    gl.bindVertexArray(this.empty); this.shocks = this.shocks.filter((k) => (k.t += dt) < .9);
    for (const k of this.shocks) { u = use('shock'); const q = 1 - Math.exp(-k.t * 4.5); gl.uniform3fv(u.tint, k.color); for (let i = 0; i < 3; i++) { gl.uniform4f(u.ring, X.out + .2 + i * .5 * q, k.a, 0, .2 + q * (4.6 - i * 1.1)); gl.uniform1f(u.dim, .035 * (1 - q) + .012); gl.uniform1f(u.amount, (1 - k.t / .9) ** 2 * (.9 - i * .25) * k.power); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 194); } }
    this.drawSprites(current, S);

    /* 번짐 */
    gl.colorMask(true, true, true, true);
    gl.disable(gl.BLEND); gl.bindVertexArray(this.empty); const pass = (name, from, to, extra) => { const { p, u } = this.programs[name]; gl.useProgram(p); gl.bindFramebuffer(gl.FRAMEBUFFER, to ? to.f : null); gl.viewport(0, 0, to ? to.w : main.w, to ? to.h : main.h); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, from.t); gl.uniform1i(u.a, 0); gl.uniform2f(u.px, 1 / from.w, 1 / from.h); extra?.(u); gl.drawArrays(gl.TRIANGLES, 0, 3); };
    for (let i = 1; i < T.length; i++) pass('down', T[i - 1], T[i], (u) => gl.uniform1f(u.cut, i === 1 ? .5 : 0));
    gl.enable(gl.BLEND); for (let i = T.length - 1; i > 1; i--) pass('up', T[i], T[i - 1]); gl.disable(gl.BLEND);
    pass('final', main, null, (u) => { gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, T[1].t); gl.uniform1i(u.b, 1); gl.uniform1f(u.bloom, .2 + .12 * this.energy); gl.uniform1f(u.shift, still * .0035 * this.kick); });
  }
  width(text) { let w = 0; for (const ch of text) w += this.letter(ch).wide; return w / CELL; }
  spot(p, size, color, alpha) { if (this.sprite < SPRITES && alpha >= .004) this.spriteData.set([...p, size, 0, 0, 1, -1, ...color, alpha, 0], this.sprite++ * 13); }
  say(p, size, text, color, alpha, from = 0) { // from: 글줄 너비의 몇 배만큼 왼쪽에서 시작할지
    if (!text || alpha < .004) return; let pen = -from * this.width(text);
    for (const ch of text) { const g = this.letter(ch); if (this.sprite < SPRITES) this.spriteData.set([...p, size, g.x + 8, g.y, g.wide + 8, CELL, ...color, alpha, pen - 4 / CELL], this.sprite++ * 13); pen += g.wide / CELL; }
  }
  drawSprites(current, S) {
    this.sprite = 0;
    for (const s of this.slots) if (s.seq && s.age < .5) { // 방금 친 글쇠: 캐릭터가 누른 자리에서 모델 입구로 날아갑니다.
      const k = s.age / .5, soft = s.amp < 1 ? .14 : 1, go = s.from ? 1 - (1 - clamp(s.age / .13)) ** 3 : 1, fly = (p) => s.from ? p.map((v, i) => mixv(s.from[i], v, go)) : p; this.spot(fly(this.place(X.input + s.age * 3, 0, 0)), 1.6 + 2.6 * (1 - k) ** 3, s.jamo ? LIME : WHITE, .8 * soft * (1 - k) ** 2);
      if (s.jamo) { const g = 1.25 + .7 * (1 - k) ** 4, up = .85 + k * .9; this.say(fly(this.place(X.input + s.age * 2, up, 0)), g, s.jamo, LIME, (1 - k) * (soft < 1 ? .42 : 1.2), .5); this.say(fly(this.place(X.input + s.age * 2, -up, 0)), g, s.key, WHITE, (1 - k) * (soft < 1 ? .42 : 1.2), .5); }
    }
    if (current && !this.upright) { const r = current.data, d = current.age - (X.wall - X.input) / SPEED + .05; if (d > 0) r.shown.slice(0, 11).forEach((i, row) => { const y = ((FILTER_ROWS - 1) / 2 - row) * .3, kept = r.kept.includes(i), alpha = (kept ? .7 : .5 * Math.exp(-d * 5)) * Math.min(1, d * 20); if (alpha > .01) this.say(this.place(X.wall - .12, y, 1.62), Math.min(.36, 1.75 / this.width(r.list[i])), r.list[i], kept ? MIX : WHITE, alpha, 1); }); }
    if (S?.data) {
      const W = this.words, r = S.data, room = this.upright ? 3.2 : 3.15;
      for (const [w, text, a, color, on] of [[W.k, r.list[1], 1.95, LIME, r.index === 1], [W.e, r.list[0], -1.95, WHITE, r.index === 0], [W.m, S.mixed === undefined ? '' : r.list[S.mixed], 0, MIX, r.index > 1]]) {
        if (w.x < .03 || !text) continue; const fits = room / this.width(text), size = Math.min(Math.min(1.9, fits) * w.x, fits * 1.12), /* 튀어 오를 때도 화면 밖으로 나가지 않게 */ p = this.place(X.out, a, 0); this.spot(p, .4 + 1.1 * w.x * w.x, color, on ? .5 : .12);
        if (this.upright) { const q = this.place(X.out, a, 0); q[1] += .3 + size * .5; this.say(q, size, text, color, on ? 1.25 : .2, .5); } else this.say(this.place(X.text, a, 0), size, text, color, on ? 1.25 : .2);
      }
    }
    if (!this.sprite) return; const gl = this.gl; gl.bindVertexArray(this.sprites.vao); gl.bindBuffer(gl.ARRAY_BUFFER, this.sprites.buffer); gl.bufferSubData(gl.ARRAY_BUFFER, 0, this.spriteData, 0, this.sprite * 13);
    const { p, u } = this.programs.sprite; gl.useProgram(p); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.glyphs); gl.uniform1i(u.glyphs, 0); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, this.sprite);
  }
}
