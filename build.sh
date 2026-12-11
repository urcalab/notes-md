#!/bin/zsh
# Builds build/Notes MD.app (Apple Silicon, release, stripped, ad-hoc signed).
# The icon is drawn by Tools/make-icon.swift; run it again after changing the drawing.
#   ./build.sh            build the app
#   ./build.sh install    build and copy it to /Applications
set -euo pipefail
cd "${0:A:h}"

swift build -c release --arch arm64
bin="$(swift build -c release --arch arm64 --show-bin-path)/NotesMD"

app="build/Notes MD.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp "$bin" "$app/Contents/MacOS/NotesMD"
strip -x "$app/Contents/MacOS/NotesMD"
codesign --force --sign - "$app"

echo "$app: $(du -sh "$app" | cut -f1)"

if [[ "${1:-}" == "install" ]]; then
  ditto "$app" "/Applications/Notes MD.app"
  echo "Installed in /Applications/Notes MD.app"
fi
