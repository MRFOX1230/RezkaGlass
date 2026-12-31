#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
cd "$PROJECT_DIR"

VERSION="${1:-1.0.0}"
APP_PATH="$PROJECT_DIR/build/RezkaGlass.app"
DMG_NAME="RezkaGlass-${VERSION}-arm64.dmg"
DMG_PATH="$PROJECT_DIR/build/$DMG_NAME"
STAGING_DIR="$PROJECT_DIR/build/dmg_staging"

if [ ! -d "$APP_PATH" ]; then
    echo "▸ RezkaGlass.app не найден — запускаю bundle_app.sh..."
    "$SCRIPT_DIR/bundle_app.sh"
fi

echo "▸ Подготовка DMG ($DMG_NAME)..."
rm -rf "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$STAGING_DIR"

cp -R "$APP_PATH" "$STAGING_DIR/RezkaGlass.app"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
    -volname "RezkaGlass ${VERSION}" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

rm -rf "$STAGING_DIR"
echo "✔ Готово: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
