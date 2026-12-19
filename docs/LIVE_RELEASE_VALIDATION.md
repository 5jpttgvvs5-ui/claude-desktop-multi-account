# Live OAuth and release validation

This document is a manual acceptance plan. It does not claim that a live OAuth test, packet capture, Developer ID signing, or Apple notarization has already occurred.

## A. Two-account OAuth isolation

Use two test Claude accounts that you control. Do not paste passwords, authorization codes, callback URLs, cookies, or tokens into issue trackers or chat.

1. Back up both existing profiles and verify that each backup can be read.
2. Start Claude Multi Account and register two profiles with distinct names.
3. Confirm the profile directories are distinct and that neither resolves through a symbolic link.
4. Enable the manager as the `claude://` handler before beginning either sign-in.
5. Sign in to profile A. When the browser returns to macOS, select A. Verify in the selected Claude window that the expected test identity is active.
6. Repeat for profile B and select B.
7. Verify A is still signed in as A and B as B. Close and reopen both app copies and repeat the identity check.
8. Start both sign-in attempts close together. Confirm callbacks appear as separate queue entries and selecting one does not deliver it to the other profile.
9. Cancel one browser sign-in and confirm the unrelated profile remains unchanged.
10. Record macOS version, Claude version, app build SHA-256, test date, pass/fail, and redacted screenshots only.

Pass criteria: both accounts remain independently authenticated across restart; each callback is delivered only to the selected profile; no raw callback URL or credential appears in logs.

## B. Manager-only network observation

Run `bash scripts/audit-manager-network.sh` on the target Mac after building the app. Close Claude Desktop and browsers first. Keep the manager idle for at least 90 seconds, then repeat while navigating its local UI.

The script samples the manager PID using `nettop` and `lsof`. Preserve the generated report with the build hash and macOS version. A 1-second polling interval can miss transient sockets, so the report is supporting evidence rather than proof of zero network activity. For release sign-off, supplement it with a process-attributed packet capture or endpoint security monitor and confirm that any browser/Claude traffic is excluded from the manager process.

Pass criteria: no manager-owned outbound connection, DNS request, update request, telemetry, or upload during idle and ordinary local UI operations.

## C. Backup/restore integration

The regression suite now exercises a real macOS `ditto` archive round trip using a uniquely named synthetic profile directory and the current user's Keychain. It writes a known file, creates an encrypted backup, mutates the live file, restores the backup, and verifies the original bytes and private file permissions. It does not use or overwrite a real Claude profile. Keychain access remains part of the app's normal backup path and should be verified separately on the target Mac.

Run `bash tests/regression.sh` on macOS. Preserve the CI log and confirm the integration test passes on both Apple Silicon and Intel runners if both architectures are release targets.

For a final manual test, make a separate disposable Claude test profile, create a backup, restore it to a clean test profile, and verify sign-in and local data. Never use the only copy of a real profile as a test fixture.

## D. Developer ID signing and notarization

1. Install a valid Developer ID Application certificate in the macOS login keychain.
2. Configure a notarytool Keychain profile locally using Apple's supported workflow. Do not commit credentials or export private keys into CI logs.
3. Build with `SIGN_IDENTITY="Developer ID Application: ..."`.
4. Run `SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="..." bash scripts/notarize-app.sh`.
5. Verify `codesign --verify --deep --strict`, `xcrun stapler validate`, and `spctl --assess` on the final app.
6. Test the stapled app on a clean Mac or a clean macOS user account.

Pass criteria: Developer ID signature is valid, notarization is accepted, the ticket is stapled, Gatekeeper assessment succeeds, and the app launches without bypass instructions.

## Evidence checklist

- [ ] Two independent OAuth sign-ins verified in Claude UI
- [ ] Simultaneous callback routing tested
- [ ] Manager-only network report captured and reviewed
- [ ] macOS ditto + Keychain backup round trip passed in CI
- [ ] Developer ID signature verified
- [ ] Apple notarization accepted and ticket stapled
- [ ] Clean-machine Gatekeeper launch passed
