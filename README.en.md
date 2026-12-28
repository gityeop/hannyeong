# Hannyeong · 한녕

[한국어](README.md) · [Roadmap](https://github.com/gityeop/hannyeong/issues/52) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Hannyeong is a macOS input method for people who type both Korean and English on a Korean two-set keyboard. A local model decides which language you meant as you finish a word.

[![Release](https://img.shields.io/github/v/release/gityeop/hannyeong)](https://github.com/gityeop/hannyeong/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/gityeop/hannyeong/total)](https://github.com/gityeop/hannyeong/releases)
[![License](https://img.shields.io/github/license/gityeop/hannyeong)](LICENSE)

## Install

1. On an Apple Silicon Mac running macOS 15 or later, download the arm64 **.pkg** from [Releases](https://github.com/gityeop/hannyeong/releases/latest). The installer places the app in `~/Library/Input Methods` for your account.
2. Choose **한녕** in the menu bar input menu. Give the model a moment to load on first use.
3. If it is missing, sign out and back in. You can also add **한녕** under Korean in System Settings → Keyboard → Text Input → Edit → +.

## Try it

In a blank document, type `dkssud`. The composing text reads `안녕` before you press Space. English words may also appear in Hangul until you press Space or Return.

Some words are ambiguous. Typing `to go ` can initially produce `새 해 `. Finish `home` with a space and the preceding words can change to `to go`. Revising previous words requires Accessibility access. You can disable this in **설정 → 일반 → 앞 단어 자동 교정** and keep automatic conversion of the current word.

| Key | Action |
| --- | --- |
| Right Command | Switch the current or just-finished word to the other layout. Hannyeong remembers a word you switch twice |
| Right Command twice | Choose a correction to remember. Press Esc to cancel |
| Esc while composing | Keep the current word in English |

After you switch the same word twice, Hannyeong uses your choice from then on where the text before it fits. Pressing the key again to undo a switch is not remembered, and saved corrections come first. Turn this off or delete everything in **설정 → 일반 → 고친 단어 기억**, or delete single words in **설정 → 저장된 교정**.

## Compatibility and privacy

[Version 0.4.30](https://github.com/gityeop/hannyeong/releases/tag/v0.4.30) improved typing in Keynote, Pages and Numbers. In those apps, language selection happens at word boundaries and earlier words stay unchanged.

During secure input, Hannyeong switches to a system English layout. See [the password-field report and resolution](https://github.com/gityeop/hannyeong/issues/29). Language decisions and learned corrections stay on your Mac. For a word you switch with Right Command, Hannyeong saves the keys, the direction and count, the model's score and ID, and the day of last use in a file only your account can read. It never saves the text around the word, and learns nothing in password fields or at terminal password prompts. It keeps up to 500 words and deletes any unused for 180 days. The diagnostic log at `~/Library/Logs/Hannyeong/diagnostic.log` never contains typed text. Typing records are off by default, and releases have no setting to turn them on. A Mac where a development diagnostic build turned them on keeps saving words and language switches after updating to a release, only on that Mac and without password fields. Update checks and downloads use the network. You can manage them in **설정 → 정보 → 업데이트**.

The project uses the [MIT license](LICENSE). [Third-party libraries](README.md#포함된-오픈소스) retain their own licenses.
