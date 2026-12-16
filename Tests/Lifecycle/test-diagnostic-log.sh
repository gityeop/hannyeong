#!/usr/bin/env bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_QA="$TASK_ROOT/.build/diagnostic-log-qa"
mkdir -p "$TASK_QA"
xcrun swiftc -parse-as-library -swift-version 5 "$TASK_ROOT/Sources/HannyeongInputRuntime/DiagnosticLog.swift" \
    "$TASK_ROOT/Tests/Lifecycle/DiagnosticLogQA.swift" -framework AppKit -o "$TASK_QA/DiagnosticLogQA"
"$TASK_QA/DiagnosticLogQA"
