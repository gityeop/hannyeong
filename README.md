# 한녕 — 한·영 자동 전환 입력기

**한녕**은 ‘한영키 이제는 안녕’를 줄인 말로 Mac에서 두벌식 키를 그대로 치면 문맥에 따라 한글·영어·혼합어로 자동 확정하는 InputMethodKit 입력기입니다. 판별은 앱에 들어 있는 로컬 모델이 이 Mac 안에서 합니다.

[![Release](https://img.shields.io/github/v/release/gityeop/hannyeong)](https://github.com/gityeop/hannyeong/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/gityeop/hannyeong/total)](https://github.com/gityeop/hannyeong/releases)
[![License](https://img.shields.io/github/license/gityeop/hannyeong)](LICENSE)

[English guide](README.en.md) · [Roadmap](https://github.com/gityeop/hannyeong/issues/52) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

## 입력과 호환성

`dkssud`를 입력하면 `안녕`으로 조합됩니다. 영어로 쓴 단어는 공백을 입력할 때 문맥에 따라 영어로 바뀝니다.

- [0.4.30](https://github.com/gityeop/hannyeong/releases/tag/v0.4.30)에서 Keynote·Pages·Numbers의 한글 입력을 개선했습니다. 이 앱들에서는 단어를 마칠 때 언어를 판별하며 앞 단어 자동 교정은 꺼집니다.
- [암호 입력창 전환 문제](https://github.com/gityeop/hannyeong/issues/29)의 제보와 처리 과정을 확인할 수 있습니다.

## 설치

[Releases](https://github.com/gityeop/hannyeong/releases/latest)에서 `Hannyeong-<버전>-arm64.pkg`를 내려받아 엽니다. 설치 프로그램은 Apple 공증을 받았고, 관리자 암호 없이 이 사용자 계정의 `~/Library/Input Methods`에 설치합니다.

- **요구 사항:** Apple Silicon Mac, macOS 15.0 이상. 실제 설치·입력은 macOS 27.2에서 확인했습니다.
- 설치 후 메뉴바 입력 메뉴에서 **한녕**을 선택합니다. 처음 쓸 때 모델을 읽느라 잠시 준비 시간이 걸립니다.
- 메뉴에 한녕이 없으면 **로그아웃 후 다시 로그인**하세요. 최근 macOS는 새 입력 소스를 로그아웃 전까지 목록에 반영하지 않는 경우가 있습니다([Apple 포럼](https://developer.apple.com/forums/thread/775526)). 그래도 없으면 시스템 설정 → 키보드 → 텍스트 입력 → 입력 소스 → 편집 → **+** → 한국어 → **한녕**을 추가합니다.

설정 → 정보 → 업데이트에서 자동 확인과 자동 다운로드·설치를 켜거나 끌 수 있습니다. **업데이트 확인…**으로 즉시 확인할 수도 있습니다. 자동으로 다운로드한 업데이트는 한녕이 종료될 때 적용합니다. 자동 업데이트 기능이 없는 이전 버전은 새 pkg를 내려받아 한 번 설치해야 합니다.

## 사용법

키체인 인증창 등 보안 입력 중에는 시스템 영문 자판(ABC, 없으면 U.S. 등)으로 전환하고, 끝나면 한녕으로 돌아옵니다. 이 전환은 입력 내용이나 암호를 읽지 않고 macOS의 보안 입력 상태만 확인합니다.

기본 입력은 두벌식 한글입니다. `dkssud`를 치면 Space 전부터 `안녕`이 미확정 문자열로 보이고, Space·Return·숫자·문장부호에서 영문 유지 여부를 판별해 확정합니다. 영어 키도 입력 중에는 두벌식 한글로 보이다가 영어로 판별되면 영어로 바뀝니다.

한글·영어 양쪽으로 읽히는 앞 단어도 Space에서 먼저 확정합니다. 뒤 단어로 언어가 분명해지면 이미 확정한 앞부분까지 함께 고칩니다. 예를 들어 `to `, `go `를 친 뒤에는 `새 해 `가 조합 영역 없이 남고, `home`이나 `home을` 뒤 Space·Return에서 앞부분이 `to go`로 바뀝니다. 끝의 공백을 지웠다 다시 치거나, 확정된 문구에서 커서를 옮겼다가 같은 문구 끝으로 돌아와 이어 쳐도 재교정할 수 있습니다. 자동 교체는 입력란의 위치와 기존 글자가 기록에 일치하는지 확인한 뒤에만 수행합니다. 다른 위치에서 새로 입력하거나 확정된 단어 자체를 삭제하면 그 기록은 해제됩니다. 앞 단어 교정에는 손쉬운 사용 권한이 필요합니다. 권한이 없으면 설정 → 일반 맨 위에 안내가 나오며, **손쉬운 사용 설정 열기**를 눌러 허용한 뒤 macOS의 인증을 완료합니다.

앞 단어를 다시 고치지 않으려면 **설정 → 일반 → 앞 단어 자동 교정**을 끕니다. 설정은 즉시 적용되고 다음 실행에도 유지됩니다. 끄면 이미 확정한 단어는 그대로 두며, 현재 단어의 한영 자동 변환과 오른쪽 ⌘ 수동 전환·교정은 계속 사용할 수 있습니다.

- **오른쪽 ⌘ 한 번:** 입력 중이거나 방금 확정된 단어를 한글↔영어 반대로 바꿉니다. 누를 때마다 한글과 영어 입력 모드가 번갈아 전환됩니다. 이 동작은 저장된 교정에 등록하거나 개인 학습에 반영하지 않습니다.
- **글자를 선택하고 오른쪽 ⌘ 한 번:** 선택한 글자를 반대 자판으로 다시 읽어 바꿉니다. 예를 들어 `스크린tit을`에서 `tit`을 선택하고 누르면 `스크린샷을`이 됩니다. 선택에 영문이 섞여 있으면 영문만 한글로 바꾸고 원래 있던 한글은 그대로 두며, 한글만 있으면 영문으로 바꿉니다(`ㅅㄷㄴㅅ` → `test`). 숫자·기호·공백은 그대로 둡니다. 바꿀 글자가 없으면 평소처럼 한영을 전환하고, 바꾼 뒤에는 이어 치는 단어가 바뀐 언어로 시작합니다. 터미널과 게임 채팅창에서는 동작하지 않습니다.
- **오른쪽 ⌘ 빠르게 두 번:** 방금 변환한 단어의 교정 후보창을 엽니다. **1 또는 2**를 누르거나 후보를 클릭하면 글자를 바꾸고 ‘항상’으로 저장합니다. 같은 키 입력에는 문맥에 관계없이 교정이 적용됩니다. ↑↓로 이동하고 Return으로 확정하며 Esc로 취소합니다.
- 단어 뒤에 `.`·`?` 같은 기호와 공백을 입력한 뒤에도 교정할 수 있으며, 기호·공백은 그대로 보존합니다.
- 저장 당시 문맥에만 교정을 적용하려면 설정 → 저장된 교정에서 기억 방식을 ‘문맥과 함께’로 바꿉니다.
- **Esc:** 타이핑 중이던 단어를 영어로 반환합니다.


**설정 → 통계**에서는 한녕이 대신 처리한 한영 전환과 교정 횟수, 날짜별 활동, 앱별 횟수, 아낀 시간 추정치를 볼 수 있습니다. 아낀 시간은 자동 전환 1회 1초, 앞 단어 자동 교정 3초, 오른쪽 ⌘ 전환·교정 후보 선택 2초로 계산한 추정치입니다.

설정 창은 입력 메뉴에서 열거나 다음 명령으로 엽니다.

```sh
open "$HOME/Library/Input Methods/Hannyeong.app" --args --settings
```

## 개인정보

- **판별은 로컬 안에서만 합니다.** 입력 내용은 전송하지 않습니다. 네트워크는 업데이트 확인과 다운로드에 사용합니다.
- **교정과 개인 학습은 로컬에만 저장합니다.** 교정 기록과 개인 보정값은 `~/Library/Application Support/Hannyeong/`에 저장하고 어디에도 전송하지 않습니다. 이 폴더를 지우면 모두 초기화됩니다.
- **진단 로그에는 입력 내용을 남기지 않습니다.** 입력 상태, 앱 번들 ID, 이유와 오류만 `~/Library/Logs/Hannyeong/diagnostic.log`에 최대 3개 파일(각 5MB)로 남깁니다.
- **입력 기록은 기본으로 꺼져 있고, 정식판에는 켜는 메뉴가 없습니다.** 개발용 진단 빌드에서 켠 Mac만 정식판으로 업데이트한 뒤에도 이어서 기록합니다. 이때 입력한 단어와 한영 전환을 `~/Library/Application Support/Hannyeong/training-data/`에 최대 500MB까지 저장합니다. 암호 입력란과 터미널의 암호 입력은 저장하지 않으며, 기록을 어디에도 전송하지 않습니다. 끄려면 터미널에서 `defaults delete com.yeop.inputmethod.Hannyeong trainingData.enabled`를 실행합니다.
- **사용 데이터를 수집하지 않습니다.** 분석 도구나 원격 수집 기능이 없습니다.
- **통계는 이 Mac에만 남습니다.** 설정 → 통계의 기록은 날짜별·앱별 횟수(자동 전환, 앞 단어 교정, 오른쪽 ⌘ 전환·교정, 선택 영역 변환)만 `~/Library/Application Support/Hannyeong/usage-stats.json`에 저장합니다. 입력한 글자는 저장하지 않으며, 같은 화면에서 기록을 끄거나 지울 수 있습니다.

## 라이선스

한녕 자체 코드는 [MIT 라이선스](LICENSE)를 따릅니다. 아래 라이브러리에는 각각의 라이선스가 적용됩니다.

## 포함된 오픈소스

- [libhangul](https://github.com/libhangul/libhangul): 한글 조합, LGPL-2.1-or-later
- [Sparkle](https://sparkle-project.org/): macOS 자동 업데이트, MIT

## 자동 업데이트 배포

공증과 스테이플을 마친 `Hannyeong.app`에서 `scripts/build-update.sh /절대/경로/Hannyeong.app /새/출력/폴더`를 실행하면 서명된 업데이트 ZIP과 `appcast.xml`을 만듭니다. 앱의 버전과 빌드 번호를 이전 배포보다 높여야 합니다. ZIP은 해당 GitHub Release에 올리고, 생성된 `appcast.xml`은 `website/appcast.xml`로 반영해 사이트를 배포합니다. 스크립트는 업로드하거나 사이트를 배포하지 않습니다.

업데이트 서명 키는 이 Mac의 키체인 계정 `com.yeop.inputmethod.Hannyeong`에 있습니다. 처음 서명할 때 macOS가 이 키의 키체인 접근 허용을 요청할 수 있습니다. 개인 키를 저장소에 넣지 않습니다. 공개 키는 앱의 `SUPublicEDKey`에 고정되어 있으므로 이후 배포에서도 같은 서명 키를 사용해야 합니다. 자동 업데이트 기능이 없는 0.4.1 이하 버전은 0.4.7 pkg를 한 번 설치해야 합니다.

로컬 업데이트 엔진 검사: `Tests/Updater/test-updater.sh` (Developer ID 서명 인증서 필요). 실제 Sparkle와 로컬 HTTP 서버를 사용해 버전 판별, 잘못된 피드 처리, 자동 업데이트 설정 저장, 별도 테스트 앱의 다운로드·설치·재실행, 변조된 ZIP 거부를 검사합니다. 설치 검사는 임시 테스트 서명 키를 사용하며 배포 키나 설치된 한녕을 변경하지 않습니다.

실제 Chrome 입력란 검사: `Tests/BrowserSession/test-browser.sh`. 기본 textarea와 서식 있는 입력란에서 두벌식 물리 키를 15ms·120ms 간격으로 입력합니다. 검사 중에는 Chrome을 활성 창으로 유지해야 하며, 설치된 한녕에 손쉬운 사용 권한이 필요합니다.
