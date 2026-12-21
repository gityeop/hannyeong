#!/usr/bin/env bash
# Usage: test-late-shift.sh [resources]. Needs the installed model, like scripts/test-direct-input.sh without arguments.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_QA="$TASK_ROOT/.build/late-shift-qa"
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
    "$TASK_QA/DirectInputHarness.swift" Tests/DirectInput/LateShiftQA.swift "$TASK_QA/NativeTextView.o" -o "$TASK_QA/LateShiftQA"
"$TASK_QA/LateShiftQA" "${1:-$HOME/Library/Input Methods/Hannyeong.app/Contents/Resources}"
