# 한녕

Mac에서 한영키를 누르지 않고 치면, 문맥에 맞게 한글과 영어로 바꿔 주는 입력기입니다.

[![Release](https://img.shields.io/github/v/release/gityeop/hannyeong)](https://github.com/gityeop/hannyeong/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/gityeop/hannyeong/total)](https://github.com/gityeop/hannyeong/releases)
[![License](https://img.shields.io/github/license/gityeop/hannyeong)](LICENSE)

[홈페이지](https://hannyeong.app) · [English](README.en.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

두벌식 자판으로 `dkssud`를 치면 `안녕`이 됩니다. `hello`처럼 영어 단어를 치면 문맥을 보고 영어로 바꿉니다.

## 설치

Apple silicon Mac과 macOS 15 이상이 필요합니다.

1. [최신 버전](https://github.com/gityeop/hannyeong/releases/latest)에서 `.pkg` 파일을 내려받아 엽니다.
2. 메뉴 막대의 입력 메뉴에서 **한녕**을 고릅니다.
3. 입력 메뉴의 **설정…**을 열고, 안내가 보이면 **손쉬운 사용** 권한을 허용합니다.

입력 메뉴에 한녕이 없으면 로그아웃한 뒤 다시 로그인하세요. 그래도 없으면 [직접 추가](docs/usage.md#입력-메뉴에-한녕이-없을-때)합니다.

## 잘못 바뀌었을 때

| 키 | 하는 일 |
| --- | --- |
| 오른쪽 ⌘ 한 번 | 치고 있거나 방금 친 단어를 한글↔영어로 바꿉니다. |
| 오른쪽 ⌘ 빠르게 두 번 | 교정 후보를 엽니다. 고른 결과는 저장되어 다음에도 쓰입니다. |
| 글자를 선택하고 오른쪽 ⌘ 한 번 | 선택한 글자를 한글↔영어로 바꿉니다. |
| Esc | 치고 있던 단어를 영어로 되돌립니다. |

같은 단어를 오른쪽 ⌘로 두 번 고치면 기억해 두고, 다음부터 문맥에 맞을 때 고친 대로 씁니다. **설정 → 일반 → 고친 단어 기억**에서 끌 수 있습니다.

앱마다 다른 점과 자세한 설정은 [사용 안내](docs/usage.md)에 있습니다.

## 개인정보

- 한글과 영어는 Mac 안에서 구분하며, 입력한 내용을 전송하지 않습니다.
- 네트워크는 업데이트를 확인하고 내려받을 때만 씁니다.
- 교정, 기억한 단어, 통계는 이 Mac의 `~/Library/Application Support/Hannyeong/`에만 저장합니다.
- 진단 로그에는 입력한 글을 남기지 않습니다.

무엇을 저장하고 어떻게 지우는지는 [개인정보 안내](docs/privacy.md)에 있습니다.

## 문의

버그는 [Issues](https://github.com/gityeop/hannyeong/issues)에, 질문과 제안은 [커뮤니티](https://github.com/gityeop/hannyeong-community/discussions)에 남겨 주세요.

## 라이선스

한녕의 코드는 [MIT 라이선스](LICENSE)를 따릅니다. 포함된 오픈소스에는 각각의 라이선스가 적용됩니다.

- [libhangul](https://github.com/libhangul/libhangul): 한글 조합, LGPL-2.1-or-later
- [Sparkle](https://sparkle-project.org/): 자동 업데이트, MIT
- [KcELECTRA-small-v2022](https://huggingface.co/beomi/KcELECTRA-small-v2022): 판별 모델의 원본, MIT
- [wordfreq](https://github.com/rspeer/wordfreq): 낱말 빈도표의 원자료, Robyn Speer, CC BY-SA 4.0 ([출처와 바꾼 점](Resources/Hannyeong/wordfreq-NOTICE))
