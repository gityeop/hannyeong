#!/usr/bin/env bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_QA="$TASK_ROOT/.build/server-lock-qa"
mkdir -p "$TASK_QA"
xcrun swiftc -parse-as-library -swift-version 5 "$TASK_ROOT/Sources/Hannyeong/ServerLock.swift" \
    "$TASK_ROOT/Tests/Lifecycle/ServerLockQA.swift" -o "$TASK_QA/ServerLockQA"
"$TASK_QA/ServerLockQA"
