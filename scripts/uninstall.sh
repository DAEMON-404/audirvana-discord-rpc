#!/bin/bash
# Removes the LaunchAgent and binary. Keeps config (~/.config/audirvana-rpc) unless --purge.
set -uo pipefail
LABEL="${IDENTIFIER:-xyz.daemon-sec.audirvana-rpc}"
PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null && echo "stopped $LABEL"
rm -f "$PLIST" "${HOME}/.local/bin/audirvana-rpc" && echo "removed plist + binary"
if [ "${1:-}" = "--purge" ]; then
  rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/audirvana-rpc" "${HOME}/Library/Caches/audirvana-rpc" "${HOME}/Library/Logs/audirvana-rpc.log"
  echo "purged config, cache, log"
fi
echo "To forget the Automation grant: tccutil reset AppleEvents xyz.daemon-sec.audirvana-rpc"
