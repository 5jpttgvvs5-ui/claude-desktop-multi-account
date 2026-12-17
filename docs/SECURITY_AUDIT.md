# Hardening audit — 2026-12-17

## Executive summary

The repository is an experimental profile manager, not a verified multi-account sign-in solution. Separate profile directories are only one part of account isolation. The two most important upstream reports remain unresolved in the public issue tracker at the time of this review:

- [#98549](https://github.com/anthropics/claude-code/issues/98549): a sign-in callback initiated by a second running Claude Desktop instance can be delivered to the first-registered instance. The issue was open when checked on 2026-12-17.
- [#115907](https://github.com/anthropics/claude-code/issues/115907): a stealth-update relaunch can drop `--user-data-dir` and reopen the default profile or fail to restart the additional instance. The issue was also open when checked on 2026-12-17, although its current label is `invalid`.

The manager can improve routing interception and profile checks, but it cannot guarantee that Claude Desktop itself accepts a callback through a selected app copy or preserves launch arguments through its own updater. Those behaviors must be tested on the target Claude build.

## Findings by severity

### Critical / release blocker

**OAuth callback target is not verifiable.** The manager can receive a `claude://` URL, present a chooser, and ask macOS to open the URL with an app bundle path. Launch Services acceptance is not proof that the intended Claude process consumed it. The original upstream report demonstrates that the default protocol-handler behavior can focus the wrong instance. A real two-account OAuth test is a release blocker.

### High

**Claude updater can lose profile launch context.** The manager does not control Claude's internal stealth-update/relaunch path. A copied bundle may still update itself or relaunch without the expected user-data directory. The app must not silently report the profile as running unless process inspection finds the expected executable and profile argument. Manual post-update verification remains mandatory.

**Process detection was too dependent on human-readable command text.** Shell-quoted command output can be ambiguous for paths with spaces or repeated prefixes. The hardening branch uses macOS process APIs to retrieve executable paths and argv, and matches the parsed profile argument exactly. Kernel process inspection may still be unavailable for protected or short-lived processes; in those cases the manager must fail closed rather than infer a profile.

**Launcher ownership was under-specified.** Previously, an existing path with the expected launcher filename could be removed without proving it belonged to this app. The hardening branch now requires a matching bundle identifier and a project-owned marker before replacement or deletion. Existing unmarked paths are intentionally preserved.

### Medium

**Single-slot callback state could overwrite a pending callback.** Replaced with an in-memory FIFO, duplicate suppression, queue limit, expiration, cancellation, and retry retention when dispatch fails. Automated tests cover queue semantics; end-to-end delivery is separate.

**URL-handler restoration assumed Claude was always the prior handler.** The manager now saves the prior handler identifier and tries to restore it when routing is disabled. A removed or unavailable prior application can still make restoration imperfect; this needs manual testing.

**LaunchAgent and app-copy operations remain platform-sensitive.** File paths, user LaunchAgent state, code signing, APFS cloning and macOS version behavior require macOS integration tests.

### Low / operational

- Multiple windows may share one Dock icon.
- App-copy refresh and external app updates need clear user messaging.
- Encrypted profile backup/restore is implemented with AES-GCM, an account-name-bound authentication context, and a Keychain-held device-only key. Automated tests cover round-trip encryption, wrong-account rejection, and tamper detection. End-to-end ditto archive/restore still requires macOS validation.
- A successful compile does not prove account separation or OAuth correctness.

## Security and privacy controls

- Callback URLs must never be written to persistent logs or diagnostics.
- Callback display must omit path, query, fragment, user-info and port.
- Profile directories and registry/log paths require conservative permissions and symlink checks.
- Deletion is limited to directories and launchers whose ownership can be established.
- The manager must never inspect or export Claude authentication databases, cookies, tokens or browser storage.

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
