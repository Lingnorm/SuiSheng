#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

out="${1:-$PWD/build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
name='随声.app'
stage="$(mktemp -d "$out/.stage.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/$name"
mkdir -p "$app/Contents/"{MacOS,Resources} "$stage/AppIcon.iconset"
/usr/bin/plutil -lint Resources/{Info,Entitlements}.plist
/bin/cp Resources/Info.plist "$app/Contents/Info.plist"
/bin/cp Resources/Appreciation.jpg "$app/Contents/Resources/Appreciation.jpg"
/bin/cp LICENSE "$app/Contents/Resources/LICENSE"
/usr/bin/xcrun swift Tools/Icon.swift "$stage/AppIcon.iconset"
/usr/bin/iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
/usr/bin/xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 \
  -O -whole-module-optimization -module-name SuiSheng Sources/*.swift \
  -o "$app/Contents/MacOS/SuiSheng"
/usr/bin/codesign --force --sign "${SIGNING_IDENTITY:--}" --options runtime \
  --entitlements Resources/Entitlements.plist "$app"
/usr/bin/codesign --verify --strict --verbose=2 "$app"
if [[ -e "$out/$name" ]]; then
  id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$out/$name/Contents/Info.plist" || true)"
  if [[ "$id" != 'local.suisheng.dictation' || -L "$out/$name" ]]; then
    echo '目标目录已有同名的其他文件，请指定另一个输出目录。' >&2
    exit 1
  fi
  mv "$out/$name" "$stage/previous.app"
fi
if ! mv "$app" "$out/$name"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$out/$name"; fi
  exit 1
fi
echo "已生成 $out/$name"
