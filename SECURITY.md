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

Callback URLs can contain credentials in paths as well as query strings and fragments. The UI therefore shows only a redacted scheme/host preview, and the logger rejects messages containing a `claude:` URL.

## Reporting a vulnerability

Do not publish working credentials or an exploit that exposes another person's account. Use GitHub's private vulnerability reporting feature if enabled for this repository. Otherwise contact the repository maintainer through a private channel and include a minimal redacted reproduction.
