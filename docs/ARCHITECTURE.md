# Architecture

## Components

- **SwiftUI manager:** account list, add/import/remove actions, routing toggle, and callback chooser.
- **Profile registry:** local TSV metadata in `~/Library/Application Support/claude-multi-account/accounts.tsv`.
- **Claude app copies:** one APFS clone per additional profile under the manager's application-support directory.
- **Profile data:** separate Claude `--user-data-dir` folders under `~/Library/Application Support/Claude-<name>`.
- **URL routing:** when enabled, the manager registers for `claude://` and installs a per-user LaunchAgent that reclaims the scheme after Claude re-registers itself.
- **Per-profile launchers:** small app bundles under `~/Applications/Claude Multi Account`.

## Sign-in callback flow

1. The browser or Claude sends a `claude://` URL to Launch Services.
2. The manager receives the URL and stores it in memory as a pending callback.
3. The UI displays a redacted scheme/host summary. The path, query, fragment and user-info are not displayed or logged.
4. The user chooses an account.
5. The manager starts that account if needed, waits for its process to appear, and asks macOS to open the original callback URL using the selected app bundle path.

## Trust boundaries

- Claude profile directories are sensitive local state. The manager does not inspect their contents.
- The callback URL is authentication-sensitive input. It is transient in-memory data and must never be copied into logs, analytics, screenshots or issues.
- Registry entries are treated as untrusted metadata. Account names and managed app paths are validated before app-copy deletion or launch.
- The manager's LaunchAgent runs with the current user's privileges and exists only while routing is enabled.

## Non-guarantees

The app depends on version-sensitive Claude Desktop command-line behavior and macOS Launch Services routing. The callback handoff must be manually verified after Claude Desktop updates. A successful compile does not prove that OAuth callback delivery reaches the intended running instance.
