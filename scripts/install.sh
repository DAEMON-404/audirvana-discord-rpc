#!/bin/bash
# Installs audirvana-rpc as a per-user LaunchAgent. Invoked by `make install` (expects BIN, IDENTIFIER, VERSION).
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="${BIN:-.build/audirvana-rpc}"
LABEL="${IDENTIFIER:-xyz.daemon-sec.audirvana-rpc}"
DEST_DIR="${HOME}/.local/bin"
DEST="${DEST_DIR}/audirvana-rpc"
CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/audirvana-rpc"
PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
LOG="${HOME}/Library/Logs/audirvana-rpc.log"
UID_NUM="$(id -u)"

[ -x "$BIN" ] || { echo "missing $BIN — run 'make build' first" >&2; exit 1; }

mkdir -p "$DEST_DIR" "$CFG_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
install -m 755 "$BIN" "$DEST"
echo "installed $DEST ($(codesign -dv "$DEST" 2>&1 | sed -n 's/^Identifier=//p'))"

if [ ! -f "$CFG_DIR/config.json" ]; then
  install -m 644 config.example.json "$CFG_DIR/config.json"
  echo "wrote default config $CFG_DIR/config.json"
fi

sed -e "s|@BIN@|$DEST|g" -e "s|@HOME@|$HOME|g" launchd/"$LABEL".plist.in > "$PLIST"
chmod 644 "$PLIST"
plutil -lint "$PLIST" >/dev/null

# (re)load: bootout is expected to fail on first install
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
launchctl kickstart -k "gui/$UID_NUM/$LABEL"
sleep 2
echo
launchctl print "gui/$UID_NUM/$LABEL" 2>/dev/null | grep -E '^\s*(state|pid|last exit code)' || echo "(agent not listed?)"
echo
echo "log: $LOG"
tail -n 5 "$LOG" 2>/dev/null || true
cat <<MSG

If macOS shows "audirvana-rpc wants access to control Audirvana Studio" — click Allow.
(Approval is remembered until the binary is rebuilt; re-approve after 'make install' if asked.)
Diagnostics:  audirvana-rpc probe     ·  tail -f $LOG
MSG
