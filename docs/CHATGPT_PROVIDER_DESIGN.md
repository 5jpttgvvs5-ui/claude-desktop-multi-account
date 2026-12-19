# ChatGPT desktop profiles — provider design

Status: design proposal only. No ChatGPT runtime support is implemented by this document or by the current release.

## Goal

Extend the macOS manager to support multiple ChatGPT identities alongside Claude without sharing profile state, overwriting the user's existing ChatGPT/Codex session, or treating one provider's OAuth flow as another provider's.

The first target is the current ChatGPT macOS desktop app, not ChatGPT Classic. A browser-profile mode may be delivered earlier as a lower-risk option.

## Current product facts

- OpenAI's current desktop app combines ChatGPT and Codex in one macOS/Windows app. The December 2026 desktop update places Chat and Work in one conversation experience; Codex remains a separate view with separate history. Cloud Work chats sync across web, mobile, and desktop. See [Moving to the new ChatGPT desktop app](https://help.openai.com/en/articles/20001276-moving-to-the-new-chatgpt-desktop-app) and [ChatGPT release notes](https://help.openai.com/en-us/articles/6825453-chatgpt-release-notes).
- The current ChatGPT macOS app requires macOS 14 or later and an Apple Silicon or Intel Mac. The Claude manager currently supports macOS 13+, so the ChatGPT adapter must perform its own OS-version check rather than raising the requirement for Claude. See [Downloading the ChatGPT macOS app](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app).
- OpenAI's documented account switcher supports up to two signed-in accounts on ChatGPT web and mobile, with only one account active at a time. The article does not list the desktop app as a supported account-switcher surface. This is not proof that two native desktop instances are supported. See [Using multiple ChatGPT accounts on web and mobile](https://help.openai.com/en/articles/20001068-using-multiple-chatgpt-accounts-on-web-and-mobile).
- Codex supports ChatGPT sign-in via a browser flow that returns to the desktop/CLI client. Its auth documentation describes cached credentials and `CODEX_HOME`; `cli_auth_credentials_store = "file"` stores CLI auth in `CODEX_HOME/auth.json`. Treat that file as a password. See [Codex authentication](https://developers.openai.com/codex/auth) and [Codex configuration reference](https://developers.openai.com/codex/config-reference).

## Why Claude code cannot be reused directly

Claude profiles are built around separate app copies, `--user-data-dir`, a `claude://` URL handler, and a PID-targeted Apple Event. ChatGPT has a different desktop runtime and a Codex authentication/data layer. The manager must not assume that:

- Claude's `--user-data-dir` alone isolates ChatGPT conversations, Codex state, and login credentials.
- ChatGPT uses the `claude://` callback scheme or the same Apple Event event handling.
- copying and re-signing ChatGPT.app is safe. Official app signatures, bundle identity, updater behavior, entitlements, and login return-to-app behavior must remain intact.
- the existing Claude registry's three-column TSV is a suitable schema for both providers.

Keep Claude's current adapter unchanged while adding a separate ChatGPT adapter.

## Profile isolation model

Use a provider-qualified identity: `(provider, profileName)`. The same display name may exist under Claude and ChatGPT without colliding.

Proposed root:

```text
~/Library/Application Support/claude-multi-account/
  registry-v2.json
  profiles/
    chatgpt/
      <profile-id>/
        electron-user-data/
        codex-home/
        browser-profile/       # optional, only for an isolated sign-in browser
        runtime-state/
    claude/
      ...                      # keep existing Claude paths during migration
```

Each ChatGPT profile must have:

1. A unique Electron user-data directory for local app state, cookies, caches, and local databases.
2. A unique `CODEX_HOME` for Codex configuration, projects metadata, history, and profile-local CLI auth.
3. `cli_auth_credentials_store = "file"` so Codex CLI credentials are written under that profile's `CODEX_HOME/auth.json`. Do not use `keyring` or `auto` for the first isolation implementation: a shared OS credential store could undermine per-profile isolation unless the actual app's credential namespace is proven independent.
4. A profile-specific browser context for authentication only when needed. Do not reuse the user's default browser cookie jar to sign into multiple accounts unless the user explicitly chooses that behavior.
5. A pinned path to the Codex CLI bundled with the installed ChatGPT app. Never silently use a globally installed Codex binary from `PATH`.

Candidate launch contract (must be validated against the installed ChatGPT build before shipping):

```sh
CODEX_HOME="<profile>/codex-home" \
CODEX_ELECTRON_USER_DATA_PATH="<profile>/electron-user-data" \
CODEX_CLI_PATH="<installed-chatgpt-app>/.../codex" \
  /usr/bin/open -n -a "<installed ChatGPT.app>" --args \
  --user-data-dir="<profile>/electron-user-data"
```

`CODEX_HOME` and `cli_auth_credentials_store` are documented Codex settings. The use and exact behavior of `CODEX_ELECTRON_USER_DATA_PATH`, `CODEX_CLI_PATH`, and the desktop app's acceptance of `--user-data-dir` must be confirmed against the currently installed app. They are not treated here as stable public ChatGPT multi-instance APIs.

Do not clone, patch, re-sign, or change the bundle identifier of the official ChatGPT app. Start the same signed app bundle as a separate process only if a real macOS proof-of-concept demonstrates that the current build supports it. If the app prevents a second independent instance or ignores the profile overrides, stop and use isolated browser profiles as the supported fallback.

## Authentication and callback safety

- Let the official ChatGPT/Codex sign-in UI perform OAuth. Never read, synthesize, edit, copy, or replay OAuth tokens, cookies, `auth.json`, or browser storage to make an account appear signed in.
- Do not register a global `chatgpt://`, `codex://`, or localhost callback handler until the current app's actual login callback mechanism has been observed and documented. The official browser sign-in flow returning to Codex does not by itself document a callback scheme or authorize intercepting it.
- First prove whether each profile's browser flow returns to the correct process. If it cannot be routed reliably, require the user to complete sign-in in that profile's own official window or keep native ChatGPT multi-account support disabled.
- Keep callback URLs and any auth-related data out of logs, analytics, crash reports, screenshots, and test fixtures. Never expose profile tokens through diagnostic UI.
- Distinguish ChatGPT account state from workspace selection. Switching workspaces within one account is not a separate account profile.

## Process inspection and launch safety

Build a ChatGPT-specific process inspector. It must identify the signed official ChatGPT executable, the main Electron process (not renderer/utility children), the expected `--user-data-dir`, and the expected profile launch context.

The current Claude inspector reads executable paths and argv. That is not enough to prove ChatGPT's environment variables. The new inspector must validate the profile's effective `CODEX_HOME` and CLI path without logging or persisting the complete process environment. If macOS does not permit reliable validation, report the profile state as unknown and disable launch, remove, backup, and restore operations rather than guessing.

Use the same safety invariants as Claude: fresh process snapshots before launch or mutation, exact PID activation, no duplicate profile launches, staged file changes, rollback on failure, and fail-closed behavior when identity cannot be verified.

Use small manager-owned launcher bundles with unique internal URLs only to select a profile. Do not take over the official ChatGPT OAuth URL scheme.

## Registry and migration

- Introduce a versioned provider-aware registry, keyed by provider plus profile ID/name.
- Migrate the existing Claude TSV entries as Claude profiles only. Never infer a ChatGPT profile from a Claude directory name.
- Validate paths, reject symlinks, restrict file size and permissions, and atomically replace registry state.
- Leave existing `~/Library/Application Support/Codex`, `~/.codex`, ChatGPT Classic data, default browser data, and the existing ChatGPT login untouched by default.
- Import or copy existing Codex data only through a separate, explicit, user-confirmed action with a backup and rollback.

## Backup model

ChatGPT profile backups may contain auth/session material in both Electron storage and `CODEX_HOME`. Reuse only the generic encrypted archive engine after it supports provider-bound authenticated metadata. Bind encryption/authentication data to both provider and profile ID; do not permit a Claude backup to restore as ChatGPT or vice versa.

Backups must be opt-in, local, encrypted, size-limited, and restored only while every process using that profile is stopped. Recovery keys remain plaintext key material and must be stored separately. Never include a shared/default browser profile unless the user explicitly opts in and sees a warning.

## Delivery phases

### Phase 1 — browser profiles (lower risk)

- Add a ChatGPT Web provider that launches a distinct browser user-data directory per profile.
- Keep the native ChatGPT app and the user's default browser profile untouched.
- Verify two ChatGPT accounts can remain signed in in separate browser windows at the same time, with no cookie sharing.
- Clearly state that OpenAI's own account switcher is a different feature and activates only one account at a time.

### Phase 2 — native ChatGPT proof of concept

- On macOS 14+, inspect the installed official app's version, signature, bundle ID, packaged Codex CLI path, and actual launch arguments.
- Test one disposable profile with separate Electron data and `CODEX_HOME`, then test a second profile.
- Verify `auth.json` stays inside the correct `CODEX_HOME` and no credentials enter a shared Keychain namespace.
- Test the official browser login return path for both profiles without intercepting or editing tokens.
- If the proof of concept cannot demonstrate isolation and deterministic callback return, do not expose the native provider in the UI.

### Phase 3 — provider integration

- Introduce a `ProviderAdapter` contract for profile paths, app validation, launch, process inspection, callback strategy, and backup metadata.
- Keep Claude and ChatGPT launch, authentication, callback, and process rules inside separate adapters.
- Add provider filtering and provider-specific status/warnings to the UI.
- Add regression tests for provider-key collisions, path validation, symlinks, process mismatch, auth-store location, rollback, and cross-provider backup rejection.

### Phase 4 — acceptance

Do not mark ChatGPT support stable until all of these pass on the target Mac and current ChatGPT release:

- Two ChatGPT desktop processes launch concurrently using separate profile stores.
- Two test accounts authenticate independently and each callback returns to the intended profile.
- Chat history and account settings reflect the correct account; Codex state/history stays in the correct `CODEX_HOME`.
- Signing into or signing out of one profile never changes the other profile.
- The original ChatGPT app session, default browser profile, `~/.codex`, and `~/Library/Application Support/Codex` remain unchanged.
- App restart, ChatGPT update, and manager restart preserve the correct profile or fail closed.
- Backup/restore and cross-Mac recovery are tested with disposable accounts.
- Apple Silicon and Intel builds pass, and official app signature validation remains intact.

## Known limitation

OpenAI documents account switching for web and mobile, not simultaneous multi-instance support for the native desktop app. Third-party launchers have explored separate Codex/Electron homes, but these are workarounds that must be revalidated for every app release; they are not OpenAI-supported interfaces. Until Phase 2 succeeds, the safe available route for simultaneous desktop sessions is separate browser profiles, not multiple copies of the native ChatGPT app.

## References

- [Multiple ChatGPT accounts on web and mobile](https://help.openai.com/en/articles/20001068-using-multiple-chatgpt-accounts-on-web-and-mobile)
- [Moving to the new ChatGPT desktop app](https://help.openai.com/en/articles/20001276-moving-to-the-new-chatgpt-desktop-app)
- [ChatGPT macOS app requirements](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)
- [Codex authentication](https://developers.openai.com/codex/auth)
- [Codex configuration reference](https://developers.openai.com/codex/config-reference)
- [Unofficial third-party example exploring multiple ChatGPT desktop profiles](https://github.com/eshirdel/Multi-Profile-for-ChatGPT) — implementation reference only; not an OpenAI endorsement or compatibility guarantee.