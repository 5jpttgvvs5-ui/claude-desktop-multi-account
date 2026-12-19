# Network policy

## Application policy

Claude Multi Account is intended to operate locally. The manager must not initiate outbound network requests.

The application must not:
- check for, download, or install application updates;
- contact GitHub Releases, an appcast, or any update service;
- send analytics, telemetry, diagnostics, crash reports, or usage metrics;
- upload account data, profile folders, backups, callback URLs, tokens, cookies, logs, or other files;
- contact third-party APIs or remote services.

The Sparkle updater integration and its menu command have been removed. No update mechanism is provided by the application.

## User-initiated links

The app contains links to its GitHub repository, releases page, and issue tracker. These are ordinary UI links. They open the user's default browser only after the user explicitly selects them. The manager does not poll or fetch those pages in the background.

## Separate network activity

This policy applies to the Claude Multi Account manager process. Claude Desktop itself must communicate with Anthropic services to function, and the user's browser must communicate with the selected identity provider during sign-in. Those connections are not made by the manager and are not disabled by this project.

## Verification boundary

Source-level regression checks reject common updater and network-client APIs in `Sources/ClaudeAccounts`. This is a guardrail, not proof that a distributed binary has no network activity. A release must also be inspected on macOS with process-aware outbound-connection monitoring, distinguishing the manager from Claude Desktop and the browser.
