#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
cd "$PROJECT_DIR"

VERSION="${1:-1.1.2}"
VOL_NAME="RezkaGlass ${VERSION}"
APP_PATH="$PROJECT_DIR/build/RezkaGlass.app"
DMG_NAME="RezkaGlass-${VERSION}-arm64.dmg"
DMG_PATH="$PROJECT_DIR/build/$DMG_NAME"
BG_PATH="$PROJECT_DIR/build/dmg_bg_${VERSION}.png"
SETTINGS_PATH="$PROJECT_DIR/build/dmg_settings_${VERSION}.py"
ICON_PATH="$PROJECT_DIR/Resources/AppIcon.icns"

if [ ! -d "$APP_PATH" ]; then
    echo "▸ RezkaGlass.app не найден — запускаю bundle_app.sh..."
    "$SCRIPT_DIR/bundle_app.sh"
fi

# Размонтируем все возможные копии тома с таким же именем
for existing in /Volumes/"${VOL_NAME}"*(N); do
    if [ -d "$existing" ]; then
        hdiutil detach "$existing" -force >/dev/null 2>&1 || true
    fi
done

rm -f "$DMG_PATH" "$BG_PATH" "$SETTINGS_PATH"

echo "▸ Генерация Retina-фона установщика..."
swift "$SCRIPT_DIR/generate_dmg_bg.swift" "$BG_PATH" "$VERSION"

# Убеждаемся, что dmgbuild установлен
if ! python3 -c "import dmgbuild" >/dev/null 2>&1; then
    echo "▸ Установка dmgbuild (Python)..."
    python3 -m pip install --user --quiet dmgbuild
fi

cat > "$SETTINGS_PATH" <<PY
files = [r"${APP_PATH}"]
symlinks = {"Applications": "/Applications"}
icon_locations = {
    "RezkaGlass.app": (185, 215),
    "Applications": (475, 215),
}
background = r"${BG_PATH}"
window_rect = ((220, 420), (660, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = "bottom"
text_size = 13
icon_size = 128
format = "UDZO"
compression_level = 9
if __import__("os").path.exists(r"${ICON_PATH}"):
    icon = r"${ICON_PATH}"
PY

echo "▸ Сборка оформленного DMG ($DMG_NAME) через dmgbuild..."
python3 -m dmgbuild -s "$SETTINGS_PATH" "$VOL_NAME" "$DMG_PATH"

rm -f "$BG_PATH" "$SETTINGS_PATH"

# Автопроверка .DS_Store внутри собранного DMG
python3 - "$DMG_PATH" <<'PY'
import sys, subprocess, plistlib, re, tempfile, os
dmg = sys.argv[1]
mp = tempfile.mkdtemp(prefix="rezka_dmg_verify_")
try:
    subprocess.run(["hdiutil", "attach", dmg, "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mp],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data = open(os.path.join(mp, ".DS_Store"), "rb").read()
    icvp = None
    for m in re.finditer(b"bplist00", data):
        start = m.start()
        for end in range(start + 32, min(len(data), start + 16384)):
            try:
                obj = plistlib.loads(data[start:end])
                if isinstance(obj, dict) and "iconSize" in obj:
                    icvp = obj
                    break
            except Exception:
                pass
    has_pbbk = b"pBBk" in data
    has_alias = bool(icvp and "backgroundImageAlias" in icvp)
    print(f"▸ .DS_Store проверен: iconSize={icvp.get('iconSize') if icvp else None}, backgroundType={icvp.get('backgroundType') if icvp else None}, alias={has_alias}, pBBk={has_pbbk}")
    if not icvp or icvp.get("iconSize") != 128.0 or icvp.get("backgroundType") != 2 or not (has_alias or has_pbbk):
        sys.exit("ERROR: .DS_Store не содержит фон или размер иконок 128!")
finally:
    subprocess.run(["hdiutil", "detach", mp, "-force"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        os.rmdir(mp)
    except OSError:
        pass
PY

echo "✔ Готово: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
