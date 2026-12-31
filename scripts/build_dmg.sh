#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
cd "$PROJECT_DIR"

VERSION="${1:-1.0.0}"
VOL_NAME="RezkaGlass ${VERSION}"
APP_PATH="$PROJECT_DIR/build/RezkaGlass.app"
DMG_NAME="RezkaGlass-${VERSION}-arm64.dmg"
DMG_PATH="$PROJECT_DIR/build/$DMG_NAME"
RW_DMG_PATH="$PROJECT_DIR/build/RezkaGlass-${VERSION}-rw.dmg"
STAGING_DIR="$PROJECT_DIR/build/dmg_staging"
MOUNT_DIR="/Volumes/${VOL_NAME}"

if [ ! -d "$APP_PATH" ]; then
    echo "▸ RezkaGlass.app не найден — запускаю bundle_app.sh..."
    "$SCRIPT_DIR/bundle_app.sh"
fi

echo "▸ Подготовка стильного DMG ($DMG_NAME)..."
# Размонтируем предыдущий том с таким же именем, если остался
if [ -d "$MOUNT_DIR" ]; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
fi

rm -rf "$STAGING_DIR" "$DMG_PATH" "$RW_DMG_PATH"
mkdir -p "$STAGING_DIR/.background"

cp -R "$APP_PATH" "$STAGING_DIR/RezkaGlass.app"
ln -s /Applications "$STAGING_DIR/Applications"

# Генерируем Retina @2x фон окна установщика (660×420 pt / 1320×840 px)
swift "$SCRIPT_DIR/generate_dmg_bg.swift" "$STAGING_DIR/.background/dmg_bg.png" "$VERSION"

# Иконка самого DMG-тома
if [ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$STAGING_DIR/.VolumeIcon.icns"
fi

# 1. Создаём временный read-write образ
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    "$RW_DMG_PATH" >/dev/null

rm -rf "$STAGING_DIR"

# 2. Монтируем и настраиваем окно Finder (.DS_Store)
hdiutil attach "$RW_DMG_PATH" -readwrite -noverify -noautoopen >/dev/null
sleep 1

# Включаем пользовательскую иконку тома (если доступен SetFile)
if [ -f "$MOUNT_DIR/.VolumeIcon.icns" ] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_DIR" || true
fi

# Скрываем служебную папку .background
chflags hidden "$MOUNT_DIR/.background" 2>/dev/null || true

echo "▸ Настройка оформления окна Finder..."
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        delay 0.8
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {220, 140, 880, 588}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 13
        set label position of viewOptions to bottom
        set background picture of viewOptions to file ".background:dmg_bg.png"
        set position of item "RezkaGlass.app" of container window to {185, 215}
        set position of item "Applications" of container window to {475, 215}
        close
        open
        update without registering applications
        delay 1.5
        close
    end tell
end tell
APPLESCRIPT

sync
sleep 1
hdiutil detach "$MOUNT_DIR" -force >/dev/null

# 3. Конвертируем в сжатый финальный DMG
hdiutil convert "$RW_DMG_PATH" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    -o "$DMG_PATH" >/dev/null

rm -f "$RW_DMG_PATH"
echo "✔ Готово: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
