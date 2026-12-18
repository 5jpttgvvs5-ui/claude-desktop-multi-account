# Manual macOS test plan

Run this only with a backup/recoverable existing Claude profile. Do not sign out of the only working account.

1. Record the installed Claude Desktop version and macOS version.
2. Launch Claude Multi Account and add the already-working profile as the primary profile.
3. Add a second profile and confirm it creates a distinct --user-data-dir directory and a separate app copy.
4. Start both profiles. Confirm each opens its own window and that neither data directory is opened twice.
5. Enable Ask which account for links before initiating a second-account sign-in.
6. In the browser, begin sign-in for the second profile. When the callback chooser appears, select the second profile.
7. Confirm that the second window completes sign-in and shows the expected account.
8. Return to the manager and choose Sign-in completed only after verifying the account in Claude. If it did not sign in, choose Retry delivery. Do not confirm success simply because the manager accepted the send.
9. Confirm the primary profile is still signed in.
10. Send a harmless claude:// app link and check the chooser again.
11. Disable routing. Confirm Claude Desktop becomes the default claude:// handler and the LaunchAgent is removed.
12. Re-enable routing and restart the manager. Confirm the LaunchAgent points to the current app path.
13. Repeat after a Claude Desktop update. If a managed Claude copy restarts without the expected --user-data-dir, confirm the manager reports the profile state as unavailable and blocks operations instead of starting another instance.
14. For backup/restore, close every Claude process using the profile, create a backup, and verify the archive is saved with restrictive permissions. Restore on the same Mac/user Keychain and verify the old profile remains in the rollback folder.
15. To migrate to another Mac, create a backup first, export the .cmakey recovery key from the original Mac, transfer it privately, import it on the new Mac, and then restore the backup. Never store the recovery key beside the backup or share it publicly. Test missing-Keychain-key failure only with a disposable test profile.
16. While adding a disposable profile, observe that the window stays responsive during the app copy and shows Preparing/Importing progress. Confirm Start, Remove, Backup, Restore, and callback delivery cannot start conflicting work for that profile while it is busy.
17. Run backup and restore responsiveness checks only with a disposable profile. Confirm the window remains interactive, busy status clears after success/failure, and the profile can be started again after the operation finishes.
18. Crash-recovery gap diagnostic (disposable profiles only): abrupt termination/power loss during clone, launcher replacement, backup, or restore is not currently journal-recovered. Do not run this against the only working account. Record any hidden staging/rollback directories or leftover plaintext scratch files for a future recovery implementation; do not treat these cases as passing.

19. Test startup recovery only with disposable profiles: interrupt a Claude app-copy refresh after staging, interrupt launcher replacement, interrupt restore after the current profile is moved aside, and interrupt a backup after the private ZIP is written. Relaunch the manager and verify it restores only a single verified rollback, leaves ambiguous/unowned paths untouched, and removes only marked scratch directories with dead owner PIDs.
20. Confirm a deliberately unmarked UUID scratch directory is retained; this avoids deleting a directory another manager process may still be creating.
21. Verify ZIP preflight rejects path traversal, symbolic links, malformed local/central headers, and expanded-size bombs before extraction. Then verify a real encrypted backup produced by `ditto` restores successfully.
22. While a callback is being delivered or awaiting the user's sign-in confirmation, confirm the selected profile cannot be removed. Confirm account removal shows a busy state and the manager window remains responsive during bundle deletion.

Record only pass/fail, app versions, and redacted diagnostics. Never record a live callback URL or tokens.
