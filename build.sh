#!/bin/bash
# Süpürgeç.app paketini oluşturur: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

EXEC=Supurgec
OUT="build/Süpürgeç.app"

# Swift Build, Command Line Tools'taki usr ve Library dizinlerini Developer altında da arıyor.
tools=$(xcode-select -p)
if [[ "$tools" == */CommandLineTools && ! -d "$tools/Developer" ]] && [[ "$(swift build --help)" == *"default: swiftbuild"* ]]; then
  localTools="$PWD/.build/release-tools/CommandLineTools"
  mkdir -p "$localTools/Developer" "$localTools/SDKs"
  ln -sfn "$tools/usr" "$localTools/usr"
  ln -sfn "$tools/usr" "$localTools/Developer/usr"
  ln -sfn "$tools/Library" "$localTools/Developer/Library"
  ln -sfn "$tools/SDKs/MacOSX.sdk" "$localTools/SDKs/MacOSX.sdk"
  DEVELOPER_DIR="$localTools" swift build --disable-sandbox -c release
else
  swift build --disable-sandbox -c release
fi

if [ ! -f Resources/AppIcon.icns ]; then
  swift scripts/make_icon.swift Resources/AppIcon.icns
fi

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
binary="$OUT/Contents/MacOS/$EXEC"
cp ".build/release/$EXEC" "$binary"
# Yardımcıya da kopyalanan ikilide kullanıcı tarafından yazılabilir bir arama yolu bırakma.
if [[ -n "${localTools:-}" ]]; then
  paths=$(otool -l "$binary" | awk '/cmd LC_RPATH$/ {getline; getline; sub(/^ *path /, ""); sub(/ \(offset .*$/, ""); print}')
  while IFS= read -r path; do
    if [[ "$path" == "$localTools/"* ]]; then
      codesign --remove-signature "$binary"
      install_name_tool -delete_rpath "$path" "$binary"
    fi
  done <<< "$paths"
fi
cp Resources/Info.plist "$OUT/Contents/Info.plist"
cp Resources/AppIcon.icns "$OUT/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$OUT"

echo "Hazır: $(pwd)/$OUT"
