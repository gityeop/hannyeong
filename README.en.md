# Hannyeong · 한녕

A Mac input method that turns what you type into Korean or English to fit the context, with no language key to press.

[![Release](https://img.shields.io/github/v/release/gityeop/hannyeong)](https://github.com/gityeop/hannyeong/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/gityeop/hannyeong/total)](https://github.com/gityeop/hannyeong/releases)
[![License](https://img.shields.io/github/license/gityeop/hannyeong)](LICENSE)

[Website](https://hannyeong.app) · [한국어](README.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Type `dkssud` on a Korean two-set keyboard and you get `안녕`. Type an English word such as `hello` and Hannyeong uses the context to turn it into English.

## Install

You need an Apple silicon Mac with macOS 15 or later.

1. Download the `.pkg` file from the [latest release](https://github.com/gityeop/hannyeong/releases/latest) and open it.
2. Choose **한녕** in the input menu in the menu bar.
3. Open **설정…** (Settings) from the input menu and, if it asks, allow **Accessibility** access.

If 한녕 is not in the input menu, log out and back in. If it is still missing, add it in System Settings → Keyboard → Text Input → Input Sources → Edit → **+** → Korean → **한녕**.

## When a word comes out wrong

| Key | What it does |
| --- | --- |
| Right ⌘ once | Switches the word you are typing, or just typed, between Korean and English. |
| Right ⌘ twice, quickly | Opens the correction choices. Your choice is saved and used from then on. |
| Select text, then Right ⌘ once | Switches the selected text between Korean and English. |
| Esc | Turns the word you are typing back into English. |

After you fix the same word twice with Right ⌘, Hannyeong remembers it and uses your choice where it fits the context. You can turn this off in **설정 → 일반 → 고친 단어 기억** (Settings → General → Remember fixed words).

The [usage guide](docs/usage.md) (in Korean) covers differences between apps and other settings.

## Privacy

- Korean and English are told apart on your Mac, and what you type is never sent anywhere.
- The network is used only to check for and download updates.
- Corrections, remembered words and statistics are stored only on your Mac, in `~/Library/Application Support/Hannyeong/`.
- The diagnostic log never contains what you typed.

The [privacy guide](docs/privacy.md) (in Korean) lists what is stored and how to delete it.

## Contact

Report bugs in [Issues](https://github.com/gityeop/hannyeong/issues). Ask questions and share ideas in the [community](https://github.com/gityeop/hannyeong-community/discussions).

## License

Hannyeong's code is under the [MIT license](LICENSE). The open source it includes keeps its own licenses.

- [libhangul](https://github.com/libhangul/libhangul): Hangul composition, LGPL-2.1-or-later
- [Sparkle](https://sparkle-project.org/): automatic updates, MIT
- [KcELECTRA-small-v2022](https://huggingface.co/beomi/KcELECTRA-small-v2022): the model Hannyeong's own is based on, MIT
- [wordfreq](https://github.com/rspeer/wordfreq): source of the word frequency table, Robyn Speer, CC BY-SA 4.0 ([sources and changes](Resources/Hannyeong/wordfreq-NOTICE))
