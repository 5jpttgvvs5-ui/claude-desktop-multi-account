# Security policy

This is an experimental local macOS utility.

## Sensitive information

Never include any of the following in a GitHub issue, pull request, screenshot, test fixture, or log:

- A real `claude://` callback URL.
- OAuth codes, tokens, cookies, session identifiers, or browser storage.
- Contents of a Claude profile directory.
- Unencrypted copies of a profile backup.
- Personal account names or local filesystem paths, unless redacted and strictly necessary.

The optional backup feature encrypts its archive with AES-GCM and stores its 256-bit key in the current macOS user's Keychain using device-only accessibility. To restore a backup on another Mac, export the existing key as a `.cmakey` recovery-key file on the original Mac and import it on the destination Mac before restoring. The recovery-key file contains the raw 256-bit key in Base64 and is sensitive plaintext key material: anyone with both the key file and its matching backup can decrypt the profile, including session data. Store the key separately from the backup and transfer it through a private channel.

## Abrupt termination and temporary data

Startup performs best-effort reconciliation of project-owned UUID staging and rollback paths for Claude app copies and launchers. It can restore one verified previous bundle when the target is missing, and it can restore one unambiguous previous profile folder if restore moved the current profile aside before termination. It refuses to guess when multiple rollback folders exist, a destination is unowned or redirected, or process inspection is unavailable.

Backup and restore scratch folders are created with restrictive permissions and an owner-PID marker. At startup, the app removes only marked scratch folders whose recorded owner process has exited. A scratch folder without an owner marker is retained because another manager instance may still be between directory creation and marker creation.

This is not a durable transaction journal and does not make every crash point recoverable. Filesystem deletion is not a guaranteed secure erase on APFS/SSD; snapshots, copy-on-write data, filesystem backups, and wear-leveling can retain prior plaintext blocks. Backup creation writes a plaintext ZIP before encryption, and restore writes decrypted archive bytes and extracted profile data into a private scratch directory. Treat the Mac and any filesystem backups as sensitive. Do not test forced termination with the only working account.

Restore now validates the ZIP directory, local entry headers, offsets, entry paths/types, symlink attributes, duplicate names, and the total expanded size before extracting. This blocks path traversal and oversized expansion before `ditto` runs. The real `ditto` archive/restore compatibility still requires manual testing with a disposable profile.

Callback URLs can contain credentials in paths as well as query strings and fragments. The UI therefore shows only a redacted scheme/host preview, and the logger rejects messages containing a `claude:` URL.

## Reporting a vulnerability

Do not publish working credentials or an exploit that exposes another person's account. Use GitHub's private vulnerability reporting feature if enabled for this repository. Otherwise contact the repository maintainer through a private channel and include a minimal redacted reproduction.
