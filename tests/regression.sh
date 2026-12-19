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

# Release-validation helpers must remain syntactically valid.
bash -n scripts/audit-manager-network.sh
bash -n scripts/notarize-app.sh

# The updater implementation and every UI reference to it must stay removed.
if grep -R -n -E 'Updates(\.shared|\.\$found)|Check for Updates|A new version is ready' Sources/ClaudeAccounts; then
  echo "Unexpected updater UI reference found in app sources." >&2
  exit 1
fi

xcrun swiftc -module-cache-path "$scratch/modules" \
  Sources/ClaudeAccounts/{Registry,AccountFiles,CallbackPreview,CallbackQueue,ProcessInspector,ProfileBackup,OperationJournal,ClaudeAppleEventDispatcher,ManagerInstanceLock}.swift tests/Regression.swift -o "$scratch/test"
CLAUDE_MULTI_ACCOUNT_TEST_DIR="$scratch" CLAUDE_MULTI_ACCOUNT_ROOT="$scratch/state" "$scratch/test"
