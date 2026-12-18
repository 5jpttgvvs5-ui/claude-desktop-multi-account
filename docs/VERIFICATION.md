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

- [x] Hardening head `91c836b842b40a1a4cbeb111aaa848f44ab6f5b2` passed regression tests.
- [x] The same head built the universal macOS app for arm64 and x86_64.
- [x] The same head passed app signature verification.
- [x] CI run [50360427487](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/actions/runs/50360427487) completed successfully on 2026-12-18.
- [x] ChatGPT design-only head `f65eb814d8f984e82443265b18bade9797e5724d` passed the repository CI in [run 50359740568](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/actions/runs/50359740568).

## Not yet verified

These checks still require the target Mac with the installed Claude Desktop release. CI success does not substitute for them.

- [ ] App launches on macOS 13+ with Claude Desktop installed.
- [ ] Two Claude windows run simultaneously with distinct data directories.
- [ ] A second-account browser sign-in callback opens the account chooser.
- [ ] Choosing the second profile completes sign-in in the second profile.
- [ ] The original profile remains signed in after the second sign-in.
- [ ] Restart, Claude auto-update, and manager restart preserve correct profile routing.
- [ ] Disabling routing restores the previous URL handler on the target Mac.
- [ ] Encrypted backup, restore, and cross-Mac recovery-key migration pass on real macOS installations.
- [ ] Long clone/backup/restore operations keep the UI responsive and show accurate busy status.

**No live OAuth sign-in test has been performed by this repository authoring session.** Do not treat the app as production-ready until the manual checks above pass on the Claude Desktop version you use.

## Residual crash-recovery risk

- App-copy cloning and launcher replacement use staging and rollback paths for ordinary reported failures, but there is no durable operation journal or startup recovery for a force quit, power loss, or system crash between filesystem moves. A hidden staging or rollback directory may remain, and a target app/launcher path may temporarily be absent.
- Backup creation writes a plaintext ZIP archive into a private temporary directory before encryption. The directory/file permissions are restrictive and normal completion removes the scratch directory, but abrupt termination can leave that plaintext archive behind.
- Restore temporarily writes decrypted archive data and extracted profile data to a private scratch directory. Normal completion removes it, but abrupt termination can leave sensitive unencrypted material behind. A crash after moving the current profile to its rollback path but before installing the restored profile can also leave the live profile path absent.
- The current restore flow checks the expanded size after extraction, so a maliciously oversized compressed archive could consume disk space before rejection. Only restore backups created by this app and keep them private.
- These are known limitations, not passing acceptance tests. Automatic journal-based recovery, secure orphan-scratch cleanup, and bounded extraction should be implemented before describing crash recovery as production-ready.

## ChatGPT provider status

Native ChatGPT desktop profile isolation is not implemented. Draft design-only PR [#2](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/pull/2) describes separate Electron user-data and Codex homes, but no native multi-instance or OAuth routing claim is made. Claude callback handling and `--user-data-dir` are not evidence that ChatGPT will isolate correctly.
