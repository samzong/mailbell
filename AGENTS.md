# Mailbell Agent Notes

## Project Boundary

`mailbell` is a minimal macOS menu bar notifier for Gmail. It is a local notification bridge, not an email client.

Keep the product boundary tight:

- Notify on new Gmail inbox mail.
- Open Gmail Web for reading and mail management.
- Do not add mailbox UI, message body reading beyond optional notification previews, reply/archive/delete/label/compose flows, or cloud relay services unless the user explicitly changes the product scope.
- Do not introduce content polling as the primary new-mail mechanism. The current design is Gmail IMAP IDLE with a liveness re-arm timer.

## Architecture

This is a SwiftPM macOS 13+ executable app:

- Package: `Package.swift`
- App entry and menu/settings UI: `Sources/Mailbell/App/`
- OAuth, loopback redirect, token persistence: `Sources/Mailbell/Auth/`
- IMAP models/client/connection/parsing: `Sources/Mailbell/IMAP/`
- Connection state machine: `Sources/Mailbell/Service/MailMonitor.swift`, `MailMonitor+InboxCount.swift`
- Native notifications: `Sources/Mailbell/Notify/`
- Packaging metadata: `Resources/Info.plist`

The expected flow is:

```text
MenuBarExtra
-> Google OAuth desktop client with PKCE
-> Keychain token storage
-> IMAP XOAUTH2 against imap.gmail.com:993
-> SELECT INBOX
-> IMAP IDLE
-> fetch headers and an optional notification preview
-> UNUserNotificationCenter notification
-> Gmail Web
```

## Security And Data Rules

- Refresh tokens and access-token cache belong in Keychain only.
- UserDefaults may hold non-secret UI state, the account email, and IMAP checkpoint data.
- Do not log tokens, OAuth codes, client secrets, IMAP auth payloads, or raw message bodies.
- A Google desktop OAuth client secret is not confidential, but still avoid treating it as regular app text outside the configured storage path.
- IMAP requires the broad `https://mail.google.com/` scope. Do not claim a narrower Gmail API scope works for the current IMAP implementation.
- Fetch only headers by default. If the user enables message previews, read up to 4096 encoded bytes of inline text with BODY.PEEK. Never fetch attachments or save preview text in Mailbell.

## State And Reliability

Preserve the reconnect model in `MailMonitor`:

- `UIDVALIDITY` plus `lastSeenUID` is the gap-fill checkpoint.
- If `UIDVALIDITY` changes, rebaseline without notifying the backlog.
- Refresh-token failure must surface as `reauthRequired`; do not hide it behind silent retry loops.
- Network recovery and sleep/wake should force reconnect promptly.
- Keep IDLE re-arm below Gmail's 29-minute limit.

## UI Rules

- The app is accessory-style and should stay out of the Dock by default.
- Keep settings small: OAuth client configuration, account status, menu bar counter, mute notifications, message previews, start at login, sign in/disconnect.
- Native notifications need a real app bundle identifier. `make run` is useful for development, but notification verification requires a bundled app via `make install` or the packaging script.

## Build And Verification

Prefer the project Makefile targets:

```bash
make help
make build
make run
make test
make lint
make check
make install
make dmg
```

Use `make build` as the narrow compile check for normal code edits. Use `make check` before review. It requires SwiftLint and SwiftFormat.

For behavior touching notifications, login items, app bundle metadata, or launch behavior, verify with an installed/bundled app, not only `swift run` or `make run`.

## Merge gate

| Property | Local command | GitHub Actions |
| --- | --- | --- |
| Swift 6 build, formatting, strict lint, tests | `make check` | Validate macOS app / validate and Release / release |
| DMG integrity | `make dmg`, then `hdiutil verify <dmg>` | validate and release |
| Workflows and shell scripts | `actionlint` and `shellcheck Scripts/*.sh` | validate and release |
| Release policy examples | `Scripts/test-release-tag.sh` | validate and release |
| Install, upgrade and uninstall in a temporary folder | `Scripts/test-install.sh` | validate and release |
| Signing and publishing a draft release, with stand-ins for GitHub and Apple | `Scripts/test-sign-release.sh` | validate and release |
| Release version and build number | `Scripts/check-release-tag.sh <tag>` with all tags | release only |
| Website build | `idoc --dir=website` with the workflow configuration | idoc / build |

On Apple silicon, run `Scripts/check-ci.sh` to download the pinned tools and run the same checks as CI before packaging.
Review product behavior, compatibility, and public copy manually. CI does not exercise real Gmail, sleep and wake, or installed notification delivery.
As of 2026-12-21, main has no required status checks. Use `gate-miss` for missed defects and `gate-false-block` for false failures.

## Documentation

`docs/design.md` captures the current product decisions. Treat code as truth when it conflicts with docs, then update the smallest relevant doc section only when the user requested documentation changes or the code change would otherwise leave a false instruction behind.

## Pull Request Screenshots

For every UI change, include before and after screenshots in the PR body. Use the same scenario and sample data for both screenshots. Replace private information with test data before capture.

Use the comparison table in `.github/pull_request_template.md`. Upload the images as GitHub attachments and check that both images render in the PR body. For changes without a UI impact, omit the screenshots section.
