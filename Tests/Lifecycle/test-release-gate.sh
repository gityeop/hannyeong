#!/usr/bin/env bash
# The packaging scripts must refuse a diagnostic build and an app without the word table's source notice, and the plist
# releases are made from must not be a diagnostic one.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK_QA="$(mktemp -d)"
trap 'rm -rf "$TASK_QA"' EXIT
TASK_PLIST="$TASK_QA/Hannyeong.app/Contents/Info.plist"
mkdir -p "$(dirname "$TASK_PLIST")"
cp "$TASK_ROOT/Resources/Hannyeong/Info.plist" "$TASK_PLIST"
TASK_NOTICE="$TASK_QA/Hannyeong.app/Contents/Resources/ThirdParty/wordfreq-NOTICE"
mkdir -p "$(dirname "$TASK_NOTICE")"

# refused <text>: how many of the two scripts stopped with that text.
refused() {
    { HANNYEONG_RELEASE_OUT="$TASK_QA" "$TASK_ROOT/scripts/build-pkg.sh" 2>&1 || true; } > "$TASK_QA/pkg.log"
    { "$TASK_ROOT/scripts/build-update.sh" "$TASK_QA/Hannyeong.app" "$TASK_QA/update" 2>&1 || true; } > "$TASK_QA/update.log"
    grep -l "$1" "$TASK_QA/pkg.log" "$TASK_QA/update.log" | wc -l | tr -d ' '
}
[[ "$(refused wordfreq-NOTICE)" == 2 ]] || { echo "FAIL: a packaging script accepted an app without the wordfreq notice" >&2; exit 1; }
echo "old notice" > "$TASK_NOTICE"
[[ "$(refused wordfreq-NOTICE)" == 2 ]] || { echo "FAIL: a packaging script accepted a different wordfreq notice" >&2; exit 1; }
cp "$TASK_ROOT/Resources/Hannyeong/wordfreq-NOTICE" "$TASK_NOTICE"
[[ "$(refused wordfreq-NOTICE)" == 0 ]] || { echo "FAIL: a packaging script refused the current wordfreq notice" >&2; exit 1; }
# The unsigned fixture stops at the signature check that follows, so nothing is packaged.
[[ "$(refused HannyeongDiagnosticBuild)" == 0 ]] || { echo "FAIL: the release Info.plist is treated as a diagnostic build" >&2; exit 1; }
/usr/bin/plutil -insert HannyeongDiagnosticBuild -bool true "$TASK_PLIST"
[[ "$(refused HannyeongDiagnosticBuild)" == 2 ]] || { echo "FAIL: a packaging script accepted a diagnostic build" >&2; exit 1; }
[[ ! -e "$TASK_QA/update" && -z "$(find "$TASK_QA" -name '*.pkg')" ]] || { echo "FAIL: a package was written" >&2; exit 1; }
echo "PASS release gate: the release plist and the wordfreq notice pass; both packaging scripts refuse a diagnostic build and a missing or different notice"
