# Architecture

## Components

- **SwiftUI manager:** account list, add/import/remove actions, routing toggle, and callback chooser.
- **Profile registry:** local TSV metadata in `~/Library/Application Support/claude-multi-account/accounts.tsv`.
- **Claude app copies:** one APFS clone per additional profile under the manager's application-support directory.
- **Profile data:** separate Claude `--user-data-dir` folders under `~/Library/Application Support/Claude-<name>`.
- **URL routing:** when enabled, the manager registers for `claude://` and installs a per-user LaunchAgent that reclaims the scheme after Claude re-registers itself. The previous handler identifier is retained so disabling routing can restore it.
- **Process inspection:** the manager enumerates candidate PIDs, uses `proc_pidpath` for executable identity, and reads argv with `KERN_PROCARGS2` so profile matching does not depend on parsing shell-quoted `ps` output.
- **Pending callback queue:** callbacks remain in memory in FIFO order, with duplicate suppression, a queue limit, and expiry. A callback accepted by macOS remains queued until the user confirms the correct account is signed in, retries the send, or discards the callback.
- **Backup recovery:** an optional .cmakey file contains a Base64 representation of the profile backup's 256-bit AES-GCM key. Import is allowed only when no backup key already exists in the current Keychain.
- **Per-profile launchers:** small app bundles under `~/Applications/Claude Multi Account`. Replacements are staged and signature-verified before swapping; the existing launcher is kept as a rollback until installation succeeds.
- **Registry validation:** the local TSV registry is read only when it is a bounded regular file and neither the registry nor its containing root is a symbolic link.

## Sign-in callback flow

1. The browser or Claude sends a `claude://` URL to Launch Services.
2. The manager receives the URL and stores it in memory as a pending callback.
3. The UI displays a redacted scheme/host summary. The path, query, fragment and user-info are not displayed or logged.
4. The user chooses an account.
5. The manager starts that account if needed, then re-enumerates processes and verifies the selected PID, executable path, and exact `--user-data-dir` value.
6. The manager builds a standard `GURL` / `kAEGetURL` Apple Event addressed to that PID and sends it directly, without a second Launch Services handler lookup.
7. The callback remains in the in-memory queue after macOS accepts the send. The UI asks the user to verify the account in Claude, then confirm completion, retry delivery, or discard the link.
8. A successful send only proves that macOS accepted an Apple Event addressed to that PID. The user confirmation is not an acknowledgement from Claude; real two-account OAuth tests remain mandatory.

## Trust boundaries

- Claude profile directories are sensitive local state. The manager does not inspect their contents.
- The callback URL is authentication-sensitive input. It is transient in-memory data and must never be copied into logs, analytics, screenshots or issues.
- Profile backup files include local Claude profile data and may include session/authentication material. They are AES-GCM encrypted. A separately exported recovery-key file is the raw decryption secret and must be stored separately from backups.
- Registry entries are treated as untrusted metadata. Account names and managed app paths are validated before app-copy deletion or launch.
- The manager's LaunchAgent runs with the current user's privileges and exists only while routing is enabled.

## Non-guarantees

The app depends on version-sensitive Claude Desktop command-line behavior and macOS Apple Events handling. Process inspection errors fail closed. The callback handoff must still be manually verified after Claude Desktop updates. A successful compile or accepted Apple Event does not prove OAuth completed in the intended profile.
