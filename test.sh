#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-tests.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
/usr/bin/xcrun swiftc -DTESTING -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 \
    -module-name SuiShengTests Sources/*.swift Tests/*.swift -o "$stage/tests"
if [[ "${1:-}" == "--unit" ]]; then
    "$stage/tests"
    exit
fi
/usr/bin/say -v Tingting -o "$stage/voice.aiff" '今天天气很好。请帮我把明天下午三点的会议，改到星期五。'
if [[ -n "${1:-}" ]]; then
    mkdir -p "$1"
    "$stage/tests" "$stage/voice.aiff" "$1"
else
    "$stage/tests" "$stage/voice.aiff"
fi
