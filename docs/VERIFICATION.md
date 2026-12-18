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

- [x] Latest hardening head `e6567b5f5295cf8387570be2b68366d75c1e9e0a` passed the macOS regression test.
- [x] The same head built the universal macOS app for arm64 and x86_64.
- [x] The same head passed app signature verification.
- [x] CI run [50356422587](https://github.com/5jpttgvvs5-ui/claude-desktop-multi-account/actions/runs/50356422587) completed successfully on 2026-12-18.

## Not yet verified

These checks still require the target Mac with Claude Desktop installed. CI success does not substitute for them.

- [ ] App launches on macOS 13+ with Claude Desktop installed.
- [ ] Two Claude windows run simultaneously with distinct data directories.
- [ ] A second-account browser sign-in callback opens the account chooser.
- [ ] Choosing the second profile completes sign-in in the second profile.
- [ ] The original profile remains signed in after the second sign-in.
- [ ] Restart, Claude auto-update, and manager restart preserve correct profile routing.
- [ ] Disabling routing restores the previous URL handler on the target Mac.
- [ ] Encrypted backup, restore, and cross-Mac recovery-key migration pass on real macOS installations.

**No live OAuth sign-in test has been performed by this repository authoring session.** Do not treat the app as production-ready until the manual checks above pass on the Claude Desktop version you use.

## ChatGPT provider status

ChatGPT desktop profile isolation is not implemented in this release. It requires a separate provider adapter and separate authentication/data directories; Claude's callback routing and `--user-data-dir` handling are not evidence that ChatGPT will isolate correctly. See the planned provider design before attempting multi-profile use.
