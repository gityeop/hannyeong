// weights.bin: 머리말 길이(4바이트) + 이름표(JSON) + 값. 값은 f16, 또는 32개마다 배율이 하나인 8비트·10비트.
const HALF = new Float32Array(65536);
for (let i = 0; i < 65536; i++) {
  const e = i >> 10 & 31, f = i & 1023, v = e === 31 ? (f ? NaN : Infinity) : e ? 2 ** (e - 15) * (1 + f / 1024) : 2 ** -14 * (f / 1024);
  HALF[i] = i >> 15 ? -v : v;
}
export class Weights {
  constructor(buffer) {
    const size = new Uint32Array(buffer, 0, 1)[0];
    this.info = JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 4, size)));
    this.buffer = buffer; this.base = 4 + size;
  }
  shape(name) { return this.info.tensors[name][2]; }
  // rows를 주면 앞에서부터 그 줄만 읽습니다.
  read(name, out, from = 0, length) {
    const [kind, position, shape] = this.info.tensors[name], total = shape.reduce((a, b) => a * b), at = this.base + position;
    length ??= total; out ??= new Float32Array(length);
    if (kind[0] === 'q') {
      const data = new Int8Array(this.buffer, at + from, length), scale = new Uint16Array(this.buffer, at + total + from / 16, length / 32);
      const low = kind === 'q10' && new Uint8Array(this.buffer, at + total + total / 16 + from / 4, length / 4);
      for (let r = 0, i = 0; r < scale.length; r++) {
        const s = HALF[scale[r]] / (low ? 511 : 127);
        for (let k = 0; k < 32; k++, i++) out[i] = (low ? data[i] * 4 + (low[i >> 2] >> (i & 3) * 2 & 3) : data[i]) * s;
      }
    } else { const data = new Uint16Array(this.buffer, at + from * 2, length); for (let i = 0; i < length; i++) out[i] = HALF[data[i]]; }
    return out;
  }
}
