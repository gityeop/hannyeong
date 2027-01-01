#!/usr/bin/env bash
# Types with automatic detection off into a real WebKit page. Shows no window, posts no key events
# and contacts no input method, so it can run while the Mac is in use.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$TASK_ROOT"
TASK_QA="$TASK_ROOT/.build/webkit-composition-qa"
mkdir -p "$TASK_QA"
hangul=.build/dependencies/libhangul
flags=(-parse-as-library -swift-version 5 -I Sources/CLibHangul -I "$hangul/include/hangul-1.0" -I "$TASK_QA" -L "$TASK_QA" -L "$hangul/lib")
xcrun swiftc "${flags[@]}" -emit-library -static -emit-module -module-name HannyeongCore \
    Sources/HannyeongCore/*.swift -emit-module-path "$TASK_QA/HannyeongCore.swiftmodule" -o "$TASK_QA/libHannyeongCore.a"
xcrun swiftc "${flags[@]}" -emit-library -static -emit-module -module-name HannyeongInputRuntime \
    Sources/HannyeongInputRuntime/*.swift -emit-module-path "$TASK_QA/HannyeongInputRuntime.swiftmodule" -o "$TASK_QA/libHannyeongInputRuntime.a"
xcrun clang -fobjc-arc -Wno-protocol -c Tests/NativeSession/WebKitPage.m -o "$TASK_QA/WebKitPage.o"
xcrun swiftc "${flags[@]}" -import-objc-header Tests/NativeSession/WebKitPage.h \
    -lHannyeongInputRuntime -lHannyeongCore -lhangul -framework AppKit -framework Carbon -framework InputMethodKit -framework WebKit \
    Sources/Hannyeong/{CommittedInputEvents,CommittedTextSelection,CompositionPreviewSettings,CompositionSession,CorrectionStore,InlineComposition,LocalModelService,MarkedTextHost,NativeTerminalOwnership,ReplayedInputEvent,SelectedTextConversion,TerminalInputReplacement,WebKitComposition}.swift \
    Tests/NativeSession/WebKitCompositionQA.swift "$TASK_QA/WebKitPage.o" -o "$TASK_QA/WebKitCompositionQA"
# Typing counts and other personal files go to a folder of their own.
TASK_HOME="$(mktemp -d)"
trap 'rm -rf "$TASK_HOME"' EXIT
HOME="$TASK_HOME" CFFIXED_USER_HOME="$TASK_HOME" "$TASK_QA/WebKitCompositionQA"
