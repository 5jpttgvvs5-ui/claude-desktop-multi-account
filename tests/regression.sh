#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -module-cache-path "$scratch/modules" \
  Sources/ClaudeAccounts/{Registry,AccountFiles,CallbackPreview,CallbackQueue,ProcessInspector,ProfileBackup,ClaudeAppleEventDispatcher}.swift tests/Regression.swift -o "$scratch/test"
CLAUDE_MULTI_ACCOUNT_TEST_DIR="$scratch" CLAUDE_MULTI_ACCOUNT_ROOT="$scratch/state" "$scratch/test"
