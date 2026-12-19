# Claude Desktop Multi Account

An experimental macOS profile manager for running multiple Claude Desktop sign-ins side by side, with an account chooser for `claude://` callbacks.

> **Unofficial project.** Not affiliated with, endorsed by, or supported by Anthropic. “Claude” is a trademark of Anthropic.

## Important status

The core routing problem is real: macOS can deliver a `claude://` callback to the first registered Claude instance rather than the instance that initiated sign-in. See [Anthropic issue #98549](https://github.com/anthropics/claude-code/issues/98549).

This project uses separate Claude app copies and separate `--user-data-dir` folders, then offers a chooser before handing a callback to the selected app copy. **A successful live second-account sign-in has not yet been verified on the target Mac and installed Claude Desktop release.** Treat this build as experimental. Keep your existing signed-in Claude profile intact until you have tested a second account successfully.

## What it is designed to do

- Keep each account in a separate Claude data directory.
- Use an independent copy of `Claude.app` for each additional profile.
- Perform app cloning, account removal, and profile backup/restore work off the main UI thread, with per-profile progress state and conflicting actions disabled while busy.
- Run a conservative startup recovery pass for interrupted app-copy, launcher, profile-restore, and temporary-scratch operations; ambiguous or unowned paths are left untouched.
- Detect when an account's data directory is already in use, rather than deliberately opening the same profile twice.
- Optionally register this app as the `claude://` URL handler and ask which account should receive a callback.
- Queue multiple pending callbacks in memory, deduplicate identical pending links, and keep a failed dispatch available for retry.
- Inspect Claude executable paths and argv through macOS process APIs rather than parsing the human-readable command column from `ps`.
- Keep callback URLs in memory for delivery; show a redacted preview and never write the full URL to the log.
- Preserve account data when removing an account entry. Removing a profile removes only app/launcher copies managed by this tool; it does not delete the account's Claude data directory.
- Build per-profile launchers in a verified staging bundle before replacing an existing managed launcher; foreign or redirected launcher paths are left untouched.
- Offer user-selected profile backups encrypted with AES-GCM. The encryption key is held in the current macOS user's Keychain; an optional recovery-key file supports migration to another Mac.

## Release validation

The live OAuth, manager-only network observation, macOS backup integration, and Developer ID notarization acceptance plan is documented in [docs/LIVE_RELEASE_VALIDATION.md](docs/LIVE_RELEASE_VALIDATION.md). The repository includes supporting network-audit and notarization scripts; live OAuth and notarization still require a target Mac, test accounts, and the owner's Apple Developer signing setup.

## Requirements

- macOS 13 or later.
- Claude Desktop installed at `/Applications/Claude.app` or `~/Applications/Claude.app`.
- Xcode Command Line Tools with Swift 5.9 or later.

The app uses macOS frameworks only. It does not need API keys, a Claude API token, or a third-party package manager.

## Build

From the repository root:

```sh
scripts/build-app.sh
open "build/Claude Multi Account.app"
```

The local build is ad-hoc signed. macOS may require you to open it from Finder using Control-click → Open the first time. This is a developer build, not an Apple-notarized release.

## First-run walkthrough

1. Keep your current Claude Desktop profile working. Launch **Claude Multi Account**.
2. Give that existing sign-in a profile name (for example, `personal`).
3. Choose **Add account** to create the second profile, but do not start its sign-in yet.
4. Enable **Ask which account for links** in the manager **before** starting the new profile's sign-in.
5. Start the second profile and complete sign-in in the browser. When macOS sends the `claude://` callback, choose the second profile.
6. macOS may ask for Automation permission so the manager can send the callback directly to Claude. Approve **Claude Multi Account → Claude** under **System Settings → Privacy & Security → Automation**.
7. After the manager sends the link, verify the account inside Claude. Only then choose **Sign-in completed** in the manager. If Claude did not sign in, choose **Retry delivery**; the callback remains queued until confirmed or discarded.

Do not assume the callback was routed correctly just because the browser says sign-in completed. Confirm inside the selected Claude window that the expected account is signed in, then confirm the original profile remains signed in.

## Data and privacy

- Account data stays in the local Claude data folders under `~/Library/Application Support/`.
- The manager stores a small local account registry and operational log under `~/Library/Application Support/claude-multi-account/`.
- The manager does not parse or separately extract Claude cookies, tokens, browser storage, or credential databases. Optional encrypted backups archive the selected profile as a whole and may therefore contain authentication or session material; backups are local and are never uploaded.
- Full `claude://` URLs can contain authentication material. The app keeps the pending URL in memory only, redacts the preview, and does not log URL contents.
- The LaunchAgent is installed only when URL routing is enabled. Turn routing off in the app to restore Claude Desktop as the URL handler and remove the manager's LaunchAgent.

## ChatGPT support status

This release manages Claude Desktop profiles only. It does not yet create or manage separate ChatGPT desktop profiles. ChatGPT uses a different desktop/Codex runtime and authentication state, so Claude's `--user-data-dir`, `claude://` callback router, and Apple Event dispatcher are not reused for ChatGPT. See the planned provider-isolation work before relying on any third-party multi-profile workaround.

## Known limitations and risks

- Claude Desktop's handling of `--user-data-dir`, app-copy identity, and custom URL callbacks may change between releases.
- An in-app Claude auto-update may relaunch a copy without retaining its profile argument. The manager detects a managed Claude process with missing or wrong profile arguments and blocks profile-sensitive operations, but it cannot repair Claude's updater.
- A successful direct-PID Apple Event send does not prove that Claude consumed the callback or completed OAuth. The manager now keeps the callback queued until the user confirms the account in Claude; this is an explicit human check, not an independent acknowledgement from Claude.
- If process enumeration, executable-path inspection, or Claude argv inspection fails, the app reports the state as unavailable and blocks launch, removal, backup, and restore rather than assuming no Claude process is running.
- Multiple Claude windows may share the same Dock icon.
- Profile restore is protected by a durable transaction journal and startup reconciliation. App-copy and launcher recovery use best-effort filesystem reconciliation. A single verified rollback may be restored and marked scratch folders owned by an exited process may be removed; ambiguous or unmarked paths are left untouched. Filesystem deletion is not a guaranteed secure erase on APFS/SSD, so plaintext scratch remnants may still exist in snapshots or storage-level history. See [SECURITY.md](SECURITY.md); test forced termination only with disposable profiles.
- Live verification of simultaneous sign-in, callback delivery, and account isolation remains a required manual test on macOS. See [docs/VERIFICATION.md](docs/VERIFICATION.md).

## Backups

Use an account's menu to create or restore an encrypted .cmabackup file. The AES-256 key is held in the current macOS user's Keychain with device-only accessibility. Backups are bound to the profile name and cannot be restored under another account name.

After creating at least one backup, export a .cmakey recovery-key file from the original Mac, transfer it through a private channel, and import it on the new Mac before restoring the backup. The recovery-key file contains the raw 256-bit decryption key in Base64: anyone who obtains both the key file and a backup can decrypt the profile, including session data. Store the key separately from backups. Import refuses to replace an existing Keychain key so earlier backups remain recoverable. If the Keychain item is lost before exporting a recovery key, the old backups cannot be recovered.

Restore rechecks that Claude is stopped, rejects symbolic links, validates the expected archive root, and keeps the previous profile in a same-volume rollback directory. This release caps archives at 512 MiB and expanded profiles at 2 GiB because CryptoKit AES-GCM is a one-shot operation; larger profiles are rejected to bound memory use. A profile backup contains local Claude data and may include authentication/session material, so store it as carefully as the live profile. The app never uploads backups.

## Security

Do not open an issue containing a real callback URL, access token, cookie, or personal Claude profile data. Use a redacted reproduction instead. See [SECURITY.md](SECURITY.md).

## Attribution and license

This project is a modified derivative of [claude-accounts](https://github.com/tschannik/claude-accounts), originally published under the MIT License. The upstream copyright and license notice are retained in [LICENSE](LICENSE). Project-specific changes are maintained in this repository.
