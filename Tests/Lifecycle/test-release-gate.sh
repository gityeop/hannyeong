#!/usr/bin/env bash
# The packaging scripts must refuse a diagnostic build, and the plist releases are made from must not be one.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_QA="$(mktemp -d)"
trap 'rm -rf "$TASK_QA"' EXIT
TASK_PLIST="$TASK_QA/Hannyeong.app/Contents/Info.plist"
mkdir -p "$(dirname "$TASK_PLIST")"
cp "$TASK_ROOT/Resources/Hannyeong/Info.plist" "$TASK_PLIST"

refused() {
    { HANNYEONG_RELEASE_OUT="$TASK_QA" "$TASK_ROOT/scripts/build-pkg.sh" 2>&1 || true; } > "$TASK_QA/pkg.log"
    { "$TASK_ROOT/scripts/build-update.sh" "$TASK_QA/Hannyeong.app" "$TASK_QA/update" 2>&1 || true; } > "$TASK_QA/update.log"
    grep -l HannyeongDiagnosticBuild "$TASK_QA/pkg.log" "$TASK_QA/update.log" | wc -l | tr -d ' '
}
# The unsigned fixture stops at the signature check that follows, so nothing is packaged.
[[ "$(refused)" == 0 ]] || { echo "FAIL: the release Info.plist is treated as a diagnostic build" >&2; exit 1; }
/usr/bin/plutil -insert HannyeongDiagnosticBuild -bool true "$TASK_PLIST"
[[ "$(refused)" == 2 ]] || { echo "FAIL: a packaging script accepted a diagnostic build" >&2; exit 1; }
[[ ! -e "$TASK_QA/update" && -z "$(find "$TASK_QA" -name '*.pkg')" ]] || { echo "FAIL: a package was written" >&2; exit 1; }
echo "PASS release gate: the release plist passes, a diagnostic build is refused by both packaging scripts"
