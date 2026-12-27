#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Pass a development node_modules directory. Production builds never need npm.
modules="$(cd "${1:?请指定装有 Electron、CodeMirror 和 esbuild 的 node_modules 目录}" && pwd)"
bin="${2:-$modules/electron/dist/Electron.app/Contents/MacOS/Electron}"
if [[ ! -x "$bin" || ! -x "$modules/.bin/esbuild" ]]; then
    echo '找不到 Electron 或 esbuild，请先按 README 准备测试依赖。' >&2
    exit 1
fi
bin="$(cd "$(dirname "$bin")" && pwd)/$(basename "$bin")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-electron.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
cp Tests/Electron/{fixture.cjs,fixture.html,controls.js} "$stage/"
NODE_PATH="$modules" "$modules/.bin/esbuild" "$stage/controls.js" --bundle --outfile="$stage/sample.js"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 -warnings-as-errors \
    -DFOCUS_TEST Sources/{Core,FocusedInput,WeChatInput,GlassWindow,TranscriptEditor}.swift \
    Tests/Electron/Verify.swift -o "$stage/verify"
"$stage/verify" "$bin" "$stage/fixture.cjs"
