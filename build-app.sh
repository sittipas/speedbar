#!/bin/zsh
set -eu
cd "${0:A:h}"

swift build -c release
binary_dir=$(swift build -c release --show-bin-path)
stage=$(mktemp -d "${TMPDIR:-/tmp}/speedbar-package.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/SpeedBar.app"
destination="$PWD/.build/SpeedBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X "$binary_dir/SpeedBar" "$app/Contents/MacOS/SpeedBar"
cp -X Assets/SpeedBar.icns "$app/Contents/Resources/SpeedBar.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.speedbar.SpeedBar</string>
    <key>CFBundleName</key><string>SpeedBar</string>
    <key>CFBundleExecutable</key><string>SpeedBar</string>
    <key>CFBundleIconFile</key><string>SpeedBar.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$stage/previous.app"
fi
mv "$app" "$destination"
print -r -- "$destination"
