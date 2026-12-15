#!/bin/sh
# Runs every check for homeassistant.koplugin. Lua 5.1 only (KOReader runs LuaJIT, which is 5.1-compatible).
# Usage: sh tests/run_all.sh [baseline_commit]   (default baseline: dc7a6ba, the upstream commit this branch starts from)
set -e
cd "$(dirname "$0")/.."
BASE="${1:-dc7a6ba}"
LUA=lua5.1
LUAC=luac5.1
HA_TEST_SETTINGS_DIR="${HA_TEST_SETTINGS_DIR:-/tmp/ha_test_settings}"
export HA_TEST_SETTINGS_DIR

echo "== syntax =="
$LUAC -p main.lua homeassistant_api.lua homeassistant_panel.lua homeassistant_ws.lua \
    homeassistant_warmth_sync.lua homeassistant_zen_slider.lua homeassistant_lamp_dialog.lua \
    homeassistant_config.sample.lua tests/*.lua

echo "== unit: panel =="
$LUA tests/panel_test.lua

echo "== unit: websocket frames =="
$LUA tests/ws_test.lua

echo "== unit: screen warmth sync =="
$LUA tests/sync_test.lua

echo "== behaviour: main =="
$LUA tests/main_test.lua

echo "== behaviour: lamp popover and slider =="
$LUA tests/lamp_dialog_test.lua

echo "== golden: flat mode matches baseline $BASE =="
WORK="$(mktemp -d)"
mkdir -p "$WORK/baseline"
git archive "$BASE" | tar -x -C "$WORK/baseline"
$LUA tests/golden_dump.lua "$WORK/baseline" tests/fixtures/flat_config.lua > "$WORK/base.txt"
$LUA tests/golden_dump.lua . tests/fixtures/flat_config.lua > "$WORK/new.txt"
diff "$WORK/base.txt" "$WORK/new.txt"
echo "golden: identical"
rm -rf "$WORK"

echo "ALL CHECKS PASSED"
