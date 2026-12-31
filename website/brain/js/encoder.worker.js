import { Encoder } from './encoder.js?v=20270101';
let encoder;
onmessage = async ({ data }) => {
  if (data.wasm) { encoder = await Encoder.load(data.wasm, data.weights); postMessage({ ready: true }); return; }
  const out = data.rows.map((row) => encoder.run(row));
  postMessage({ id: data.id, out }, out.flatMap((o) => [o.layers.buffer, o.norms.buffer, o.edges.buffer]));
};
