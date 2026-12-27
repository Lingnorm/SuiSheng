#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bin="${1:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
if [[ ! -x "$bin" ]]; then
    echo '请将已安装的 Chromium 浏览器可执行文件路径作为第一个参数。' >&2
    exit 77
fi
stage="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-chromium.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 -warnings-as-errors \
    -DFOCUS_TEST Sources/{Audio,Bubble,Core,Dictation,FocusedInput,GlassWindow,Punctuation,SpeechEngine,TranscriptEditor,WeChatInput}.swift \
    Tests/Fixture.swift Tests/Chromium/Verify.swift -o "$stage/verify"
/usr/bin/say -v Tingting -o "$stage/voice.aiff" '明天下午三点一起开会。'
"$stage/verify" "$bin" "$PWD/Tests/Chromium/fixture.html" "$stage/voice.aiff"
