# Manual macOS test plan

Run this only with a backup/recoverable existing Claude profile. Do not sign out of the only working account.

1. Record the installed Claude Desktop version and macOS version.
2. Launch Claude Multi Account and add the already-working profile as the primary profile.
3. Add a second profile and confirm it creates a distinct `--user-data-dir` directory and a separate app copy.
4. Start both profiles. Confirm each opens its own window and that neither data directory is opened twice.
5. Enable **Ask which account for links** before initiating a second-account sign-in.
6. In the browser, begin sign-in for the second profile. When the callback chooser appears, select the second profile.
7. Confirm that the second window completes sign-in and shows the expected account.
8. Return to the manager and choose **Sign-in completed** only after verifying the account in Claude. If it did not sign in, choose **Retry delivery**. Do not confirm success simply because the manager accepted the send.
9. Confirm the primary profile is still signed in.
9. Send a harmless `claude://` app link and check the chooser again.
10. Disable routing. Confirm Claude Desktop becomes the default `claude://` handler and the LaunchAgent is removed.
11. Re-enable routing and restart the manager. Confirm the LaunchAgent points to the current app path.
13. Repeat after a Claude Desktop update to check whether the app's updater preserves the profile arguments.
14. For backup/restore, close every Claude process using the profile, create a backup, and verify the archive is saved with restrictive permissions. Restore only on the same Mac/user Keychain; verify that the old profile remains in the rollback folder and the restored profile launches. Test missing-Keychain-key failure using a disposable test profile, never by deleting the production key.

Record only pass/fail, app versions, and redacted diagnostics. Never record a live callback URL or tokens.
