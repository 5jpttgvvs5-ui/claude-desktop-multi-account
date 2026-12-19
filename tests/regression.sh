#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# The manager must not gain an updater or a network client accidentally.
if grep -R -n -E 'import Sparkle|SPUStandardUpdaterController|URLSession|URLRequest|NWConnection|NWPathMonitor|URLSessionWebSocketTask' Sources/ClaudeAccounts; then
  echo "Unexpected updater or network-client API found in app sources." >&2
  exit 1
fi

xcrun swiftc -module-cache-path "$scratch/modules" \
  Sources/ClaudeAccounts/{Registry,AccountFiles,CallbackPreview,CallbackQueue,ProcessInspector,ProfileBackup,ClaudeAppleEventDispatcher}.swift tests/Regression.swift -o "$scratch/test"
CLAUDE_MULTI_ACCOUNT_TEST_DIR="$scratch" CLAUDE_MULTI_ACCOUNT_ROOT="$scratch/state" "$scratch/test"
