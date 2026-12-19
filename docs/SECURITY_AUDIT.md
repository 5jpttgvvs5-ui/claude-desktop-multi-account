# Hardening audit — 2026-12-17

## Executive summary

The repository is an experimental profile manager, not a verified multi-account sign-in solution. Separate profile directories are only one part of account isolation. The two most important upstream reports remain unresolved in the public issue tracker at the time of this review:

- [#98549](https://github.com/anthropics/claude-code/issues/98549): a sign-in callback initiated by a second running Claude Desktop instance can be delivered to the first-registered instance. The issue was open when checked on 2026-12-17.
- [#115907](https://github.com/anthropics/claude-code/issues/115907): a stealth-update relaunch can drop `--user-data-dir` and reopen the default profile or fail to restart the additional instance. The issue was also open when checked on 2026-12-17, although its current label is `invalid`.

The manager can improve routing interception and profile checks, but it cannot guarantee that Claude Desktop itself accepts a callback through a selected app copy or preserves launch arguments through its own updater. Those behaviors must be tested on the target Claude build.

## Findings by severity

### Critical / release blocker

**OAuth completion is not observable to the manager.** The callback is now delivered through a standard PID-addressed `GURL` / `kAEGetURL` Apple Event. Immediately before sending, the manager re-enumerates processes and verifies the selected PID, executable path, and profile argument. After macOS accepts the send, the callback remains queued until the user confirms the expected account is signed in inside Claude, or retries/discards it. This removes silent queue deletion but is not an application-level acknowledgement from Claude. A real two-account OAuth test remains a release blocker.

### High

**Claude updater can lose profile launch context.** The manager cannot control Claude's internal updater. It now identifies a running managed app-copy process whose profile argument is missing, invalid, or points elsewhere; while that condition exists, it reports the state as unavailable and blocks launch, removal, backup, and restore. Manual post-update verification remains mandatory.

**Process inspection must fail closed.** The hardening branch now treats failed `ps` enumeration, unreadable Claude executable paths, and unreadable Claude argv as an unavailable process snapshot. A managed Claude copy running with a missing, invalid, or wrong `--user-data-dir` is also treated as unsafe, which catches the reported updater regression. Launch, removal, backup, and restore stop rather than interpreting an incomplete snapshot as “no Claude process.” The UI displays the unknown state and disables risky controls. Registry loading also refuses symlinked, non-regular, or oversized registry files.

**Launcher ownership and replacement were under-specified.** Existing launchers now require a matching bundle identifier and a project-owned marker before replacement or deletion. A dangling symlink at the launcher path is rejected. Rebuilds are prepared in a unique staging bundle, code-signed and verified before the current launcher is moved aside; if installation fails, the previous launcher is restored. Existing unmarked paths are intentionally preserved.

### Medium

**Single-slot callback state could overwrite a pending callback.** Replaced with an in-memory FIFO, duplicate suppression, queue limit, expiration, cancellation, and retry retention when dispatch fails. Automated tests cover queue semantics; end-to-end delivery is separate.

**URL-handler restoration assumed Claude was always the prior handler.** The manager now saves the prior handler identifier and tries to restore it when routing is disabled. A removed or unavailable prior application can still make restoration imperfect; this needs manual testing.

**LaunchAgent and app-copy operations remain platform-sensitive.** File paths, user LaunchAgent state, code signing, APFS cloning and macOS version behavior require macOS integration tests.

### Additional hardening added on 2026-12-18

**ZIP restore previously checked expanded size only after extraction.** The manager now parses the ZIP end record, central directory, and local file headers before invoking `ditto`. It validates profile-root paths, rejects traversal, absolute paths, duplicate names, symbolic links and special file entries, verifies offsets and non-overlapping payload ranges, and caps aggregate expanded bytes at 2 GiB. Synthetic regression cases cover path traversal, symlink entries, truncation, and an expanded-size bomb. A real `ditto` backup/restore round-trip remains a required target-Mac test.

**Abrupt termination previously had no startup reconciliation.** Startup now scans only UUID-named paths under managed app/launcher/profile locations. Profile restore additionally writes a durable per-operation journal before the first profile rename, advances it after each state transition, and removes it only after successful completion or safe rollback. It restores a single verified old Claude bundle/launcher when the destination is absent; it restores a single prior profile folder if the live profile path is absent and process inspection is safe. It removes only verified project-owned stale staging paths when a valid destination exists. Ambiguous, symlinked, unowned, process-in-use, and unverified paths remain untouched.

**Sensitive scratch cleanup is conservative.** Backup/restore scratch directories are private and have a PID owner marker. Startup removes a marked directory only after confirming that the recorded owner PID has exited. Directories with no owner marker are retained to avoid races with another running manager instance. Deletion is best-effort and is not a guaranteed physical erase on APFS/SSD.

**Operations now reserve profile state.** App cloning, bundle deletion, backups and restores run off the UI thread with per-profile busy state. Callback dispatch reserves the selected profile, prevents removal during send and while sign-in awaits confirmation, and the final removal snapshot also rejects updater processes with missing or incorrect profile arguments.
### Low / operational

- Multiple windows may share one Dock icon.
- App-copy refresh and external app updates need clear user messaging.
- Profile restore now has a durable, private transaction journal recording prepared, original-moved, and replacement-installed phases. Startup reconciles journaled restore transactions and preserves ambiguous rollback data; app-copy and launcher recovery remain best-effort filesystem reconciliation rather than fully journaled transactions.
- Encrypted profile backup/restore uses AES-GCM, an account-name-bound authentication context, and a Keychain-held device-only key. Optional recovery-key export/import enables migration to another Mac without replacing an existing key. The recovery-key file is raw key material and is as sensitive as the backup contents; users are warned to store it separately. Restore refuses to create a replacement key when the original is missing, checks that Claude is stopped before archive work and immediately before profile replacement, extracts on the target profile's volume, validates the expected top-level folder, and enforces 512 MiB compressed / 2 GiB expanded limits. CryptoKit is still one-shot; larger profiles require a future streaming-encryption implementation. Live archive/restore and key migration still need macOS validation.
- A successful compile does not prove account separation or OAuth correctness.

## Security and privacy controls

- Callback URLs must never be written to persistent logs or diagnostics.
- Callback display must omit path, query, fragment, user-info and port.
- Profile directories and registry/log paths require conservative permissions and symlink checks.
- Deletion is limited to directories and launchers whose ownership can be established.
- Profile backup archives the user's own Claude data directory, which may contain authentication/session material; it is locally encrypted but must be treated as highly sensitive. The manager must never separately inspect or export cookies, tokens, or browser storage.

## Required acceptance evidence

1. macOS CI passes unit/regression tests and builds both arm64 and x86_64 slices.
2. Two Claude app windows run with different profile directories.
3. A second-account browser sign-in callback is shown to the chooser and completes in the second profile.
4. The first profile remains signed in after the second sign-in.
5. Process detection correctly identifies both profiles and blocks duplicate profile launches.
6. A Claude update/restart either preserves the profile or is clearly detected and safely recovered without falling back to the default profile.
7. Routing disable restores the prior URL handler.
8. An encrypted, user-controlled backup/restore implementation is separately reviewed and tested before being advertised.

Until these conditions are met, keep the project labelled experimental.
