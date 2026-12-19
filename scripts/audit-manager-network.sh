#!/bin/bash
set -euo pipefail

APP_PATH="${1:-build/Claude Multi Account.app}"
DURATION="${DURATION_SECONDS:-90}"
OUTPUT="${OUTPUT:-network-audit-$(date -u +%Y%m%dT%H%M%SZ).txt}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "App not found: $APP_PATH" >&2
  exit 2
fi
if ! [[ "$DURATION" =~ ^[0-9]+$ ]] || (( DURATION < 10 || DURATION > 3600 )); then
  echo "DURATION_SECONDS must be between 10 and 3600." >&2
  exit 2
fi

APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"
IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist")"
echo "Launching manager for a $DURATION-second idle network observation."
echo "Keep Claude Desktop and the browser closed during this manager-only test."
open "$APP_PATH"

PID=""
for _ in $(seq 1 20); do
  PID="$(pgrep -f '/ClaudeMultiAccount
  [[ -n "$PID" ]] && break
  sleep 1
done
if [[ -z "$PID" ]]; then
  echo "Could not identify the manager PID. Find it in Activity Monitor and rerun with a controlled launch." >&2
  exit 3
fi

{
  echo "Claude Multi Account manager network observation"
  echo "UTC start: $(date -u +%FT%TZ)"
  echo "App: $APP_PATH"
  echo "Bundle ID: $IDENTIFIER"
  echo "PID: $PID"
  echo "Duration: $DURATION seconds"
  echo "Sampling: nettop and lsof once per second"
  echo
  for ((i=1; i<=DURATION; i++)); do
    if ! kill -0 "$PID" 2>/dev/null; then
      echo "Manager exited during observation at second $i."
      break
    fi
    echo "===== sample $i $(date -u +%FT%TZ) ====="
    /usr/bin/nettop -P -L 1 -p "$PID" 2>&1 || true
    /usr/sbin/lsof -nP -a -p "$PID" -i 2>&1 || true
    sleep 1
  done
  echo
  echo "UTC end: $(date -u +%FT%TZ)"
  echo "NOTE: 1-second sampling can miss shorter-lived sockets; this is supporting evidence, not proof of zero network activity."
} | tee "$OUTPUT"

echo "Wrote $OUTPUT"
 | head -n 1 || true)"
  [[ -n "$PID" ]] && break
  sleep 1
done
if [[ -z "$PID" ]]; then
  echo "Could not identify the manager PID. Find it in Activity Monitor and rerun with a controlled launch." >&2
  exit 3
fi

{
  echo "Claude Multi Account manager network observation"
  echo "UTC start: $(date -u +%FT%TZ)"
  echo "App: $APP_PATH"
  echo "Bundle ID: $IDENTIFIER"
  echo "PID: $PID"
  echo "Duration: $DURATION seconds"
  echo "Sampling: nettop and lsof once per second"
  echo
  for ((i=1; i<=DURATION; i++)); do
    if ! kill -0 "$PID" 2>/dev/null; then
      echo "Manager exited during observation at second $i."
      break
    fi
    echo "===== sample $i $(date -u +%FT%TZ) ====="
    /usr/bin/nettop -P -L 1 -p "$PID" 2>&1 || true
    /usr/sbin/lsof -nP -a -p "$PID" -i 2>&1 || true
    sleep 1
  done
  echo
  echo "UTC end: $(date -u +%FT%TZ)"
  echo "NOTE: 1-second sampling can miss shorter-lived sockets; this is supporting evidence, not proof of zero network activity."
} | tee "$OUTPUT"

echo "Wrote $OUTPUT"
