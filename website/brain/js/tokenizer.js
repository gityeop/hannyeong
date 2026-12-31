// KcELECTRA의 WordPiece 토크나이저. 이 페이지에서 칠 수 있는 글자(한글·영어·숫자·문장부호)만 다룹니다.
export class Tokenizer {
  constructor(vocab) { this.words = vocab.split('\n'); this.ids = new Map(this.words.map((w, i) => [w, i])); this.memo = new Map(); }
  encode(text) {
    const out = [];
    for (const part of text.match(/[!-/:-@[-`{-~]|[^\s!-/:-@[-`{-~]+/g) || []) out.push(...this.piece(part));
    return out;
  }
  piece(word) {
    let ids = this.memo.get(word);
    if (ids) return ids;
    ids = [];
    for (let start = 0; start < word.length;) {
      let end = word.length, id;
      for (; end > start; end--) if ((id = this.ids.get((start ? '##' : '') + word.slice(start, end))) !== undefined) break;
      if (id === undefined || word.length > 100) { ids = [1]; break; }
      ids.push(id); start = end;
    }
    if (this.memo.size > 4000) this.memo.clear();
    this.memo.set(word, ids);
    return ids;
  }
}
