#!/usr/bin/env bash
# Usage: model-qa.sh <LateShiftQA|AcronymQA|LearnedWordsQA> [resources]. Builds the DirectInputQA harness with one QA and runs it on the installed model.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_NAME="$1"
TASK_QA="$TASK_ROOT/.build/model-qa/$TASK_NAME"
cd "$TASK_ROOT"
mkdir -p "$TASK_QA/products"
products="$TASK_QA/products"
hangul=.build/dependencies/libhangul
module_flags=(-parse-as-library -swift-version 5 -I Sources/CLibHangul -I "$hangul/include/hangul-1.0" -I "$products" -L "$products" -L "$hangul/lib")
xcrun swiftc "${module_flags[@]}" -O -emit-library -static -emit-module -module-name HannyeongCore \
    Sources/HannyeongCore/*.swift -emit-module-path "$products/HannyeongCore.swiftmodule" -o "$products/libHannyeongCore.a"
xcrun swiftc "${module_flags[@]}" -D DIRECT_INPUT_QA -enable-testing -emit-library -static -emit-module -module-name HannyeongInputRuntime \
    Sources/HannyeongInputRuntime/*.swift -emit-module-path "$products/HannyeongInputRuntime.swiftmodule" -o "$products/libHannyeongInputRuntime.a"
xcrun clang -fobjc-arc -Wno-protocol -c Tests/NativeSession/NativeTextView.m -o "$TASK_QA/NativeTextView.o"
# The harness classes are file-private and the QA owns @main; the copy only lifts those two limits.
sed -e 's/^@main$//' -e 's/^private final class /final class /' Tests/DirectInput/DirectInputQA.swift > "$TASK_QA/DirectInputHarness.swift"
xcrun swiftc "${module_flags[@]}" -import-objc-header Tests/NativeSession/NativeTextView.h \
    -lHannyeongInputRuntime -lHannyeongCore -lhangul -framework AppKit -framework Carbon -framework InputMethodKit \
    Sources/Hannyeong/{CorrectionStore,NativeNotionOutput,MarkedTextHost}.swift Tests/NativeSession/CachedSelectionTextView.swift \
    "$TASK_QA/DirectInputHarness.swift" Tests/DirectInput/$TASK_NAME.swift "$TASK_QA/NativeTextView.o" -o "$TASK_QA/$TASK_NAME"
"$TASK_QA/$TASK_NAME" "${2:-$HOME/Library/Input Methods/Hannyeong.app/Contents/Resources}"
