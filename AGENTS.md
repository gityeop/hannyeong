# macOS 입력기

| 규칙 | 적용 코드와 검증 |
| --- | --- |
| 실제 키를 보낸 입력창에 조합을 연결한다. 다른 창의 등록이나 늦은 비활성화가 현재 조합을 끊어서는 안 된다. | `NativeInputEngine.handleNative`이 출력을 연결한다. `refreshConfiguration`은 저장 패널만 받는다. `CoordinatorQA`가 두 입력창의 교차 호출을 검사한다. |
| Notion의 IMK 입력창에서 호스트가 처리한 삭제는 실제 키 이벤트를 `DirectInputTap.reset(afterHostKey:)`에 전달한다. | `NativeCaretReset`과 `NativeNotionOutput`의 커서 상태가 위치를 읽는 시점을 결정한다. `NativeNotionOutputQA`가 삭제 후 빠른 한글 입력과 이전 줄 보존을 검사한다. |
| Slack의 한 줄 입력란(이모지·GIF 검색)은 화살표 키를 목록 이동에 쓰므로, 낱말을 선택하지 않고 Backspace로 지운 뒤 다시 넣는다. | `DirectFocus.commands`가 앱과 입력란 종류로 출력 방식을 정하고 `KeyboardOutput`이 키를 만든다. `DirectInputQA`의 `slackEmojiSearchChecks`가 검사한다. |
| 호스트에서 삭제한 뒤의 조합은 실제 출력 경로가 편집기에 남긴 문자열로 판정한다. | `scripts/test-direct-input.sh --native-editing`이 ChatGPT·Codex에서는 포커스된 편집기에 키 이벤트를 보내고, Notion에서는 IMK 출력 코드를 연결한다. 삭제 직후 `가나 안녕`을 다시 쓰고 앞줄과 커서 위치를 검사한다. |
| Shift 쌍자음 뒤 모음 키가 대문자로 온 두 글자(`TL`)는 Shift를 늦게 뗀 한글 키(`Tl`)로 읽는다. 영어 뒤에서는 약어로 둔다. | `ShiftedDoubleConsonant`가 모델에 넘길 키와 사전 판정을 정하고 `LocalDecisionClient.reading`이 두 입력 경로에 연결한다. `Tests/DirectInput/test-late-shift.sh`가 설치된 모델로 쌍자음 단어 110개와 영어 입력을 검사한다. |
| 열린 메뉴는 뒤에 있는 입력란을 막는다. 웹 페이지 안의 메뉴(ARIA `role="menu"`)와 이미 사라진 메뉴는 막지 않는다. 브라우저는 페이지 메뉴가 열렸다고만 알리고 닫혔다는 알림을 빠뜨릴 수 있고, 그때도 키는 페이지의 입력란이 받는다. | `InputRouteMonitor`가 열린 메뉴를 요소로 기억하고, 입력란을 확인할 때 `DirectFocus.menuKind`로 다시 읽는다. 읽지 못한 메뉴는 계속 막는다. `DirectInputQA`의 `webMenuChecks`가 닫히지 않은 페이지 메뉴, 앱 메뉴, 사라진 메뉴를 검사한다. |
| 시스템 설정의 각 패널은 별도 확장 프로세스가 그리고, 패널 안 입력란의 키도 그 프로세스가 받는다. 손쉬운 사용은 같은 입력란을 시스템 설정 앱의 것으로 알린다. 이 프로세스를 입력란의 키 대상으로 받아들이지 않으면 글자가 영어로만 들어간다. | `DirectFocus.settingsPaneKeyboardTargets`가 시스템 설정 패널 확장(`/System/Library/ExtensionKit/Extensions`, 확장점 `com.apple.Settings.extension.ui`)만 키 대상에 넣는다. `DirectInputQA`의 `settingsPaneChecks`가 검사한다. |
| 입력 서버는 한 프로세스만 연다. 두 번째 한녕이 뜨면 앱들의 입력 연결이 그쪽으로 옮겨 가고, 그 프로세스가 끝난 뒤에는 앱을 다시 켤 때까지 키가 먹지 않는다. | `ServerLock`이 시작할 때 잠금을 잡고, 잡지 못한 프로세스와 모르는 `--` 옵션은 서버를 열기 전에 끝난다. `Tests/Lifecycle/test-server-lock.sh`가 실행 중·종료 중·강제 종료된 서버를 검사한다. |
| 진단 로그에는 입력한 글자, 단어, 문맥을 넣지 않는다. 앱 번들 ID, 상태, 이유 코드, 오류 코드만 넣는다. | `DiagnosticValue`에는 자유 문자열 값이 없다. `DiagnosticError.diagnosticCode`와 `DirectFailure.detail`에 입력 내용을 넣지 않는다. `Tests/Lifecycle/test-diagnostic-log.sh`와 `DirectInputQA`의 `diagnosticRouteChecks`가 검사한다. |
| 입력 기록(`trainingData.enabled`)은 기본값이 꺼짐이고, 보안 입력·암호 입력란·터미널 암호 입력과 확인되지 않은 입력란의 글자를 저장하지 않는다. | `TrainingDataRecorder`가 저장 직전에 막고, `DirectInputTap.recordUnfinishedWords`는 확인된 입력란만 넘긴다. `scripts/test-direct-input.sh --native-editing`의 `typingRecordChecks`가 검사한다. 이전 형식(버전 1) 파일은 고치거나 지우지 않는다. |
| 입력 기록 메뉴는 진단 빌드에만 보인다. 정식판에는 켜는 메뉴가 없고, 이미 켜진 설정은 그대로 따라 기록한다. | 앱 `Info.plist`에 `HannyeongDiagnosticBuild`(true)가 있을 때만 `TrainingDataRecorder.showsSetting`이 메뉴를 보인다. 저장소의 `Info.plist`에는 넣지 않고, 이 Mac에만 설치할 빌드의 사본에 `plutil -insert HannyeongDiagnosticBuild -bool true`로 넣는다. `build-pkg.sh`와 `build-update.sh`는 이 값이 있는 앱을 거절한다. `typingRecordChecks`와 `Tests/Lifecycle/test-release-gate.sh`가 검사한다. |
