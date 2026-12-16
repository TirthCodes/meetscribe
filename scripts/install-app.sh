#!/bin/zsh
# Builds Meetscribe.app, installs it to ~/Applications, and opens it.
set -euo pipefail
cd "${0:h}/.."

swift build -c release

bundle=.build/Meetscribe.app
rm -rf "$bundle"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp .build/release/meetscribe "$bundle/Contents/MacOS/Meetscribe"
xcrun actool design/Meetscribe.icon --compile "$bundle/Contents/Resources" --app-icon Meetscribe \
    --platform macosx --minimum-deployment-target 26.4 --output-partial-info-plist .build/icon.plist \
    --errors --warnings --output-format human-readable-text >/dev/null
[[ -f "$bundle/Contents/Resources/Meetscribe.icns" ]] || { echo "the app icon did not compile"; exit 1; }
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.meetscribe</string>
    <key>CFBundleName</key><string>Meetscribe</string>
    <key>CFBundleExecutable</key><string>Meetscribe</string>
    <key>CFBundleIconName</key><string>Meetscribe</string>
    <key>CFBundleIconFile</key><string>Meetscribe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.4</string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Meetscribe records your side of the meeting. The audio stays on this Mac.</string>
</dict>
</plist>
PLIST

# A real identity keeps the recording permission across rebuilds. An ad hoc signature loses it every time.
identity=$(security find-identity -v -p codesigning | awk '/[0-9A-F]{40}/ { print $2; exit }')
[[ -n "$identity" ]] || echo "No signing identity found. macOS will ask for recording permission after every rebuild."
codesign --force --sign "${identity:--}" "$bundle"

# The app saves a running recording before it exits.
if pkill -TERM -x Meetscribe; then
    for _ in {1..50}; do pgrep -x Meetscribe >/dev/null || break; sleep 0.2; done
fi
mkdir -p ~/Applications
rm -rf ~/Applications/Meetscribe.app
cp -R "$bundle" ~/Applications/
open ~/Applications/Meetscribe.app
echo "Installed ~/Applications/Meetscribe.app"
