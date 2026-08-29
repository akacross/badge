#!/usr/bin/env bash
# Sync this release copy from the moonloader working copy (source of truth).
# Run after testing changes in-game: ./sync.sh
#
# The file set is the drop-in one: everything badge.lua requires, so the
# archive runs with nothing else installed. Same shape as autobind/sync.sh.
set -euo pipefail
SRC="/mnt/data/Games/GTA San Andreas 0.3.7/moonloader"
DST="$(cd "$(dirname "$0")" && pwd)"

# badge.lua's working copy is not always in the moonloader root - it is staged
# in temp/ while it is not installed as a loaded script. Prefer the root, fall
# back to temp/, and say which was used rather than silently syncing the wrong
# one (or, worse, failing on a path that looks correct).
if   [[ -f "$SRC/badge.lua"      ]]; then ENTRY="$SRC/badge.lua"
elif [[ -f "$SRC/temp/badge.lua" ]]; then ENTRY="$SRC/temp/badge.lua"
else echo "sync: no badge.lua in $SRC or $SRC/temp" >&2; exit 1
fi
echo "sync: entry <- $ENTRY"
cp -v "$ENTRY" "$DST/badge.lua"

mkdir -p "$DST/lib/akacross" "$DST/lib/mimgui" "$DST/lib/windows" "$DST/resource/fonts"

# The shared runtime badge actually uses. Deliberately not lib/akacross/*.lua:
# this mod does not use downloads, functions, keybinds or pad, and shipping
# them would put files in the archive nothing loads.
#
# `claims` and `badges` joined the list in 0.4.2: claims is how this mod and
# hud agree on who draws the badge, and badges is the colour -> faction map
# that used to be two tables in this file.
for f in badges claims colors config cursor deps imgui_funcs interface scale style window; do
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
