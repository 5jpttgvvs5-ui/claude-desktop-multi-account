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

## Not yet verified

These checks require a macOS runner or the target Mac:

- [ ] GitHub Actions macOS regression test passes.
- [ ] Universal arm64/x86_64 app build and signature verification pass.
- [ ] App launches on macOS 13+ with Claude Desktop installed.
- [ ] Two Claude windows run simultaneously with distinct data directories.
- [ ] A second-account browser sign-in callback opens the account chooser.
- [ ] Choosing the second profile completes sign-in in the second profile.
- [ ] The original profile remains signed in after the second sign-in.
- [ ] Restart, Claude auto-update, and manager restart preserve correct profile routing.

**No live OAuth sign-in test has been performed by this repository authoring session.** Do not treat the app as production-ready until the manual checks above pass on the Claude Desktop version you use.
