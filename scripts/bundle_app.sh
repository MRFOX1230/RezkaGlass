#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
cd "$PROJECT_DIR"

MODELS_DIR="${REZKAGLASS_MODELS_DIR:-$PROJECT_DIR/build/models}"

echo "▸ Сборка RezkaGlass (Release, arm64)..."
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP_DIR="$PROJECT_DIR/build/RezkaGlass.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/RezkaGlassApp" "$MACOS_DIR/RezkaGlass"
cp -R "$PROJECT_DIR/Shaders" "$RESOURCES_DIR/Shaders"
"$SCRIPT_DIR/fetch_models.sh"
cp -R "$MODELS_DIR" "$RESOURCES_DIR/Models"
if [ ! -f "$PROJECT_DIR/Resources/AppIcon.icns" ] && [ -f "$PROJECT_DIR/Resources/AppIconSource.jpeg" ]; then
    swift "$SCRIPT_DIR/generate_icon.swift" \
        "$PROJECT_DIR/Resources/AppIconSource.jpeg" \
        "$PROJECT_DIR/Resources/AppIcon.icns" \
        "$PROJECT_DIR/Resources/AppIcon1024.png"
fi
if [ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
if [ -f "$PROJECT_DIR/Resources/AppIcon1024.png" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon1024.png" "$RESOURCES_DIR/AppIcon1024.png"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleDisplayName</key>
    <string>RezkaGlass</string>
    <key>CFBundleExecutable</key>
    <string>RezkaGlass</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.rezkaglass.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>RezkaGlass</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.3.1</string>
    <key>CFBundleVersion</key>
    <string>131</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>RezkaGlass использует микрофон для локального голосового поиска фильмов и сериалов через TinyASR. Аудио обрабатывается исключительно на вашем Mac.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

chmod +x "$MACOS_DIR/RezkaGlass"
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
touch "$APP_DIR"

echo "✔ Готово: $APP_DIR"
