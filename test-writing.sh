#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-typing.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macos26.0 -warnings-as-errors)
xcrun swiftc "${flags[@]}" Tests/Accessibility/TextControls.swift -o "$stage/controls"
xcrun swiftc "${flags[@]}" -DFOCUS_TEST Sources/{Core,FocusedInput,WeChatInput,GlassWindow,TranscriptEditor}.swift Tests/Accessibility/Verify.swift -o "$stage/verify"
"$stage/verify"
