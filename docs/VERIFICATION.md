# Verification status

This document separates source-level checks from tests that must run on a real macOS installation.

## Source review completed

- Reviewed the upstream SwiftUI manager, account registry, app-copy management, URL routing, launcher generation, and callback display/logging paths.
- Adopted the upstream MIT-licensed implementation as a starting point and retained its MIT notice.
- Changed callback previews to show only the scheme and host. Paths, query strings, fragments, user-info and ports are not displayed.
- Kept full callback URLs out of application logs.
- Tightened profile-name parsing, local registry/log permissions, imported-directory checks, symlink handling, and exact matching of `--user-data-dir` values.
- Made app-copy refresh use a temporary clone and backup/restore path rather than deleting the existing copy before the replacement is ready.
- Added regression checks for callback redaction, log privacy, symlink-safe cleanup, and registry permissions.

## Additional findings from the hardening branch

- The upstream callback-routing report #98549 was still open when checked on 2026-12-17; it had one comment and described the callback being delivered to the first-registered running instance.
- The update/relaunch report #115907 was also still open when checked on 2026-12-17 (labelled `invalid` in the issue tracker, but not technically resolved by a maintainer reply in the issue body). Its reproduction describes the `--user-data-dir` argument being lost on stealth-update relaunch.
- Process matching has been changed to enumerate PIDs, then read executable paths and NUL-separated argv via macOS APIs. Unit coverage exercises exact argument parsing, including paths with spaces and duplicate/empty flags.
- Pending callbacks use an in-memory FIFO with duplicate suppression, capacity limits, expiry, cancellation, retry retention, and a post-send confirmation step. The callback is not removed just because macOS accepted an Apple Event; the user confirms the account inside Claude or retries/discards the link.
- Process inspection failures and unreadable Claude identity/argv now fail closed, with process-sensitive operations disabled while state is unknown.
- Registry entries are validated against canonical per-account data and app paths; existing app copies must identify as Claude before they can be managed or removed.
- Clone staging uses unique sibling paths so fixed `.new` / `.previous` filenames cannot overwrite unrelated user files. Process identity is re-read after the clone operation and immediately before moving the installed app bundle.
- Per-profile launchers are created and signed in a hidden staging bundle; the existing launcher is moved aside only after the new one verifies, and is restored if installation fails.
- Registry reads reject symbolic links, non-regular files, and registry files larger than 1 MiB.
- Regression coverage now includes dangling launcher symlink rejection.
- Backup/restore rechecks process state, restores on the same volume, rejects missing Keychain keys without creating replacements, and enforces 512 MiB compressed / 2 GiB expanded limits because the current AES-GCM path is one-shot.
- Optional recovery-key export/import supports backup migration to another Mac. The recovery file is plaintext key material; users receive a warning, and import refuses to replace an existing Keychain key.
- Managed Claude app copies that run without their configured --user-data-dir are detected as a possible updater regression, and profile-sensitive actions are blocked.
- Account launcher deletion/replacement now requires a project marker and matching bundle identifier. Unmarked launchers are left untouched.
- URL routing stores the previous registered handler and attempts to restore it when routing is disabled or LaunchAgent startup fails.
- Profile backups use AES-GCM with a Keychain-held, device-only key and bind encrypted data to the profile name. Unit coverage exercises encryption/decryption, cross-account rejection, and tamper detection; the complete archive/restore workflow still needs macOS validation.

## Verified on GitHub Actions

- [x] Hardening head `617605aed303b205e2b91221559b2c5d39b08a61` passed regression tests.
- [x] The same head built the universal macOS app for arm64 and x86_64.
- [x] The same head passed app signature verification.
- [x] CI run [50373828577](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/actions/runs/50373828577) completed successfully on 2026-12-18.
- [x] The ChatGPT provider design-only PR head `f65eb814d8f984e82443265b18bade9797e5724d` passed repository CI in [run 50359740568](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/actions/runs/50359740568).

## Additional source-level hardening

- ZIP restore now authenticates/decrypts the archive and validates its end-of-central-directory record, central-directory entries, local headers, entry offsets, file paths, entry types, symbolic-link attributes, duplicate names, and aggregate expanded size **before** invoking `ditto` extraction. ZIP path traversal, unsupported/special entries, malformed offsets, and expanded profiles above 2 GiB are rejected before extraction.
- Regression tests create synthetic ZIP archives for a valid root, path traversal, symbolic-link entries, an expanded-size bomb, and a truncated archive.
- Profile restore now writes a durable transaction journal before moving the live profile, records each completed phase with an atomic fsynced file, and reconciles pending journal entries at startup. The journal contains paths and operation metadata only, not callback URLs or secrets. App-copy and launcher recovery still use conservative filesystem reconciliation. It restores a single verified previous bundle when the target is missing, removes only verified stale project-owned staging/rollback items when a valid target exists, and leaves ambiguous, symlinked, unowned, or process-in-use paths untouched.
- Startup recovery checks profile restore rollback folders and restores the sole unambiguous previous folder if the live target is missing and Claude process state is verifiably safe.
- Backup/restore scratch directories carry a restrictive owner marker. Startup removes only marked directories whose recorded owner PID has exited; unmarked folders are deliberately retained to avoid races with another running manager instance.
- App-copy deletion, backup, restore, and clone work run off the main UI thread with per-profile busy state. Callback dispatch reserves the selected profile until delivery ends; removal is disabled during callback dispatch and while the sign-in awaits user confirmation.
- Account removal performs a fresh process check on the background worker immediately before deleting managed bundles and blocks if a process is using the profile or its expected `--user-data-dir` argument is missing/incorrect.

## Not yet verified on the target Mac

These checks still require the actual Mac and installed Claude Desktop release. CI success does not substitute for them.

- [ ] App launches on macOS 13+ with Claude Desktop installed.
- [ ] Two Claude windows run simultaneously with distinct data directories.
- [ ] A second-account browser sign-in callback opens the account chooser.
- [ ] Choosing the second profile completes sign-in in the second profile.
- [ ] The original profile remains signed in after the second sign-in.
- [ ] Restart, Claude auto-update, and manager restart preserve correct profile routing.
- [ ] Disabling routing restores the previous URL handler on the target Mac.
- [ ] A real `ditto`-generated encrypted backup restores successfully, and cross-Mac recovery-key migration works.
- [ ] Abrupt termination during disposable-profile clone, launcher replacement, backup, and restore is recovered safely on next startup.
- [ ] UI responsiveness and operation-state behavior are correct on the target Mac while deleting, cloning, backing up, restoring, and dispatching callbacks.

**No live OAuth sign-in test has been performed by this repository authoring session.** Do not treat the app as production-ready until the target-Mac acceptance checks pass.

## Remaining crash-recovery and archive limitations

- Profile restore is journaled, but app-copy and launcher recovery remain best-effort filesystem reconciliation. No journal can guarantee recovery from every possible crash point or concurrent external app updater. Ambiguous rollback sets, missing/unverified rollback bundles, failed process inspection, and unowned paths are intentionally left for manual inspection rather than guessed at.
- If the process crashes in the narrow interval after creating a scratch directory but before writing its owner marker, that unmarked folder is intentionally retained. Marked scratch folders are deleted only after the recorded owner PID is confirmed absent.
- Scratch cleanup uses filesystem deletion; APFS/SSD snapshots, copy-on-write blocks, backups, and wear-leveling mean this is **not** a guaranteed secure physical erase. A plaintext ZIP/decrypted restore archive can remain recoverable from filesystem-level remnants.
- ZIP preflight validates the structures and expanded sizes before extraction, but actual `ditto` compatibility and the complete backup/restore flow still require a real macOS test. One-shot CryptoKit AES-GCM retains the 512 MiB compressed / 2 GiB expanded limits.

## ChatGPT provider status

Native ChatGPT desktop profile isolation is not implemented. Draft design-only PR [#2](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/pull/2) describes separate Electron user-data and Codex homes, but no native multi-instance or OAuth routing claim is made. Claude callback handling and `--user-data-dir` are not evidence that ChatGPT will isolate correctly.
