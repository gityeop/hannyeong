"""앱에 든 모델을 웹용 파일로 옮깁니다. 앱 폴더를 그대로 두고 복사본에서 읽으세요.

  python3 export-model.py <복사한 Resources 폴더> ../model [--f16]

낱말 표는 8비트, 12층의 행렬은 10비트로 줄입니다(32개마다 배율 하나). --f16은 앱과 같은 정밀도로 둡니다.
"""
import gzip, json, re, sys
from pathlib import Path
import numpy as np
from safetensors.numpy import load_file

source, target = Path(sys.argv[1]), Path(sys.argv[2])
full = '--f16' in sys.argv
word_kind, layer_kind = ('f2', 'f2') if full else next((a[7:].split(',') for a in sys.argv if a.startswith('--bits=')), ('q8', 'q10'))
model = source / 'local-model'
mil = (model / 'small-encoder/encoder-f16.mlmodelc/model.mil').read_text()
blob = (model / 'small-encoder/encoder-f16.mlmodelc/weights/weight.bin').read_bytes()
found = {}
for name, shape, offset in re.findall(r'\[name = string\("encoder_(\w+?)_to_fp16"\), val = tensor<fp16, \[([\d, ]+)\]>\(BLOBFILE\(path = string\("[^"]+"\), offset = uint64\((\d+)\)', mil):
    dims = [int(n) for n in shape.split(',')]
    # 64바이트 머리말의 16번째부터 실제 값이 시작하는 위치가 적혀 있습니다.
    start = int(np.frombuffer(blob, '<u8', 1, int(offset) + 16)[0])
    found[name] = np.frombuffer(blob, '<f2', int(np.prod(dims)), start).reshape(dims)

tensors, parts, position = {}, [], 0
def put(name, value, kind):
    global position
    if kind in ('q8', 'q10'):
        limit = 127 if kind == 'q8' else 511
        rows = value.astype(np.float32).reshape(-1, 32)
        scale = np.maximum(np.abs(rows).max(1), 1e-5) # 묶음마다 배율 하나
        steps = np.clip(np.rint(rows / scale[:, None].astype('<f2').astype(np.float32) * limit), -limit, limit).astype(np.int16)
        data = (steps if kind == 'q8' else steps >> 2).astype(np.int8).tobytes() + scale.astype('<f2').tobytes()
        if kind == 'q10': # 아래 2비트는 네 개씩 한 바이트에
            low = (steps.reshape(-1, 4) & 3).astype(np.uint8)
            data += (low[:, 0] | low[:, 1] << 2 | low[:, 2] << 4 | low[:, 3] << 6).tobytes()
    else:
        data = value.astype({'f2': '<f2', 'f4': '<f4'}[kind]).tobytes()
    tensors[name] = [kind, position, list(value.shape)]
    data += bytes(-len(data) % 4)
    parts.append(data)
    position += len(data)

put('word', found['embeddings_word_embeddings_weight'], word_kind)
put('type', found['embeddings_token_type_embeddings_weight'][0], 'f2')
put('position', found['embeddings_position_embeddings_weight'], 'f2')
for name, key in [('ln.g', 'embeddings_LayerNorm_weight'), ('ln.b', 'embeddings_LayerNorm_bias'), ('project.w', 'embeddings_project_weight'), ('project.b', 'embeddings_project_bias')]:
    put(name, found[key], 'f2')
for layer in range(12):
    for key in ['attention_self_query', 'attention_self_key', 'attention_self_value', 'attention_output_dense', 'attention_output_LayerNorm',
                'intermediate_dense', 'output_dense', 'output_LayerNorm']:
        for kind in ['weight', 'bias']:
            value = found[f'encoder_layer_{layer}_{key}_{kind}']
            put(f'{layer}.{key}.{kind}', value, layer_kind if value.ndim == 2 else 'f2')
for name in ['pruner', 'head-0']:
    for key, value in load_file(str(model / f'SmallEncoder/{name}.safetensors')).items():
        put(f'{name}.{key}', value, 'f2')
config = json.loads((model / 'SmallEncoder/model.json').read_text())
head = json.dumps({'tensors': tensors, 'normalization': config['normalization'], 'policy': config['policy'], 'pool': config['mixedPoolCount']}).encode()
head += b' ' * (-(len(head) + 4) % 4)
target.mkdir(exist_ok=True)
def save(name, data):
    path = target / name
    path.write_bytes(gzip.compress(data, 9, mtime=0))
    print(name, len(data), '->', path.stat().st_size)
save('weights.bin.gz' if not full else 'weights-f16.bin.gz', len(head).to_bytes(4, 'little') + head + b''.join(parts))

vocab = json.loads(gzip.open(model / 'small-encoder/tokenizer.json.gz').read())['model']['vocab']
words = [None] * len(vocab)
for word, index in vocab.items():
    words[index] = word
lexicon = json.loads((source / 'rule-lexicon.json').read_text())
tables = {'vocab': '\n'.join(words), 'language': json.loads((model / 'mixed-decision/language.json').read_text()),
          'suffixes': json.loads((model / 'mixed-decision/suffixes.json').read_text()), 'english': lexicon['english'], 'korean': lexicon['korean']}
save('tables.json.gz', json.dumps(tables, ensure_ascii=False, separators=(',', ':')).encode())
