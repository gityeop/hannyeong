# 한녕에 기여하기 · Contributing to Hannyeong

한국어와 영어로 제보할 수 있습니다. [로드맵](https://github.com/gityeop/hannyeong/issues/52)과 [첫 기여용 이슈](https://github.com/gityeop/hannyeong/labels/good%20first%20issue)를 확인해 주세요.

## 입력 문제 제보

[기존 이슈](https://github.com/gityeop/hannyeong/issues)를 검색한 뒤 macOS와 한녕 버전, 앱 이름, 입력란 종류, 누른 키 순서, 예상 결과와 실제 결과를 적어 주세요. 실제 대화 대신 예시 단어를 사용해 주세요. 보안 문제는 [비공개로 신고](SECURITY.md)해 주세요.

For example, specify whether you typed `dkssud` in a document or a search field, what appeared before Space, and what remained after Space. Include the app, macOS and Hannyeong versions.

## 로컬 확인 · Local checks

macOS에서 Xcode 명령행 도구로 저장소 루트에서 실행합니다. Run the focused input engine check from the repository root on macOS.

```sh
Tests/NativeSession/NativeInputEngineQA/run.sh
```

이 검사는 일부 구성 요소를 대역으로 바꿔 실행합니다. 실제 입력기와 다른 앱에서 확인한 결과는 구분해 주세요.

The check uses stubs. For changes to composition, deletion or caret movement, describe any separate testing with the installed input method in a blank document. Name the host app and indicate which checks you skipped. See [AGENTS.md](AGENTS.md) and the [native input workflow](.github/workflows/native-input.yml) for related checks.

## Pull requests

Target **gityeop/hannyeong → main**. Link the issue, explain the observed behavior and list the checks you ran. For documentation changes, check both [한국어](README.md) and [English](README.en.md) links and verify menu names against the app or source.
