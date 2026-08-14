#!/usr/bin/env bash
# Sync this release copy from the moonloader working copy (source of truth).
# Run after testing changes in-game: ./sync.sh
#
# The file set is the drop-in one: everything badge.lua requires, so the
# archive runs with nothing else installed. Same shape as autobind/sync.sh.
set -euo pipefail
SRC="/mnt/data/Games/GTA San Andreas 0.3.7/moonloader"
DST="$(cd "$(dirname "$0")" && pwd)"

cp -v "$SRC/badge.lua" "$DST/badge.lua"

mkdir -p "$DST/lib/akacross" "$DST/lib/mimgui" "$DST/lib/windows" "$DST/resource/fonts"

# The shared runtime badge actually uses. Deliberately not lib/akacross/*.lua:
# this mod does not use claims, downloads, functions, keybinds or pad, and
# shipping them would put files in the archive nothing loads.
for f in colors config cursor deps imgui_funcs interface scale style window; do
    cp -v "$SRC/lib/akacross/$f.lua" "$DST/lib/akacross/$f.lua"
done

# carbJsonConfig is what akacross.config is built on; inicfg is carbJsonConfig's.
cp -v "$SRC/lib/carbJsonConfig.lua" "$DST/lib/"
cp -v "$SRC/lib/inicfg.lua"         "$DST/lib/"
cp -v "$SRC/lib/moonloader.lua"     "$DST/lib/"
cp -v "$SRC/lib/vkeys.lua"          "$DST/lib/"
cp -v "$SRC"/lib/mimgui/*.lua       "$DST/lib/mimgui/"
cp -v "$SRC/lib/mimgui/cimguidx9.dll" "$DST/lib/mimgui/"
cp -v "$SRC/lib/windows/message.lua"  "$DST/lib/windows/"

# The UI face. badge falls back to the system trebucbd.ttf if it is absent, but
# then the menu is baked at whatever Windows hands over.
cp -v "$SRC/resource/fonts/SamsungSans-Medium.ttf" "$DST/resource/fonts/"

echo "Release copy synced from moonloader working copy."
