# mailbell

<p align="center">
  <img src="Resources/logo.png" alt="Mailbell logo" width="128">
</p>

Minimal macOS menu bar notifier for Gmail.

The project goal is a local notification bridge, not an email client. The app authenticates with Google, keeps a lightweight Gmail IMAP IDLE connection alive (a performance-first, low-energy push transport), shows macOS notifications for new mail, and opens Gmail in the browser when the user wants to read.

See [docs/design.md](docs/design.md) for the full design.

## Requirements

- macOS 13 (Ventura) or newer. The DMG targets Apple silicon.
- For source builds, install Xcode with Swift 6. The standalone Command Line Tools can lack SwiftUI macros.
- For `make check`, install SwiftLint and SwiftFormat with `brew install swiftlint swiftformat`.

If `xcode-select -p` points to the standalone tools, Make uses `/Applications/Xcode.app` when available. To select another Xcode installation, set `DEVELOPER_DIR` to its `Contents/Developer` directory.
Local builds use ad-hoc signing. macOS can block a downloaded build.

## Google sign-in

Mailbell includes its Google Desktop OAuth client. Open Mailbell, choose `Add Google Account`, and complete the Google browser sign-in flow.

The app requests `https://mail.google.com/`, `openid`, and `email`. Gmail IMAP requires the full mail scope. Mailbell fetches only headers by default. If Google shows an unverified-app warning, review it and continue only if you trust this local build.

The v0.0.4 download shows the sender and subject. In builds from the main branch, turn on **Settings → Behavior → Show message preview**. This setting applies to all accounts. Mailbell reads up to 4 KB from a text part without marking the message as read. If no preview is available, the notification still shows the subject.

For local development, set the OAuth values in the shell environment or create `.env` from `.env.example` before running `make run`, `make install`, or `make dmg`.

For GitHub Actions releases, set repository secrets with:

```bash
gh secret set MAILBELL_GOOGLE_CLIENT_ID
gh secret set MAILBELL_GOOGLE_CLIENT_SECRET
```

## Build and run

```bash
make            # list targets
make build      # build debug
make format     # apply the project formatting rules
make check      # build, check formatting, lint, and run tests
make run        # run unbundled (menu bar app; notifications need a bundle)

# Install an ad-hoc signed app bundle to /Applications (enables notifications):
make install
open /Applications/Mailbell.app

# Or build a DMG:
make dmg
```

`./Scripts/package_app.sh` builds a local `build/Mailbell.app` without installing, if you prefer.

Tokens are stored in the macOS Keychain. Choose `Remove` in the account menu to request deletion of its tokens.

## Release

Before you tag a release, update `Resources/Info.plist` and commit it. Set `CFBundleShortVersionString` to the three numeric components of the release. Increase the integer `CFBundleVersion` for each new build, including prereleases.

For example, `v0.1.0-rc.1` and `v0.1.0` both use `0.1.0` as the short version. Give the stable build a higher build number. Use `-alpha.N`, `-beta.N`, or `-rc.N` for prereleases. Start each sequence at 1.

Use a full clone with all release tags. Both the version and the build number must exceed those of all earlier release tags. Before you create a tag, run `Scripts/check-release-tag.sh v0.1.0-rc.1` with the proposed tag. The check fails while any other tag that starts with `v` does not follow this format; rename or delete such a tag first.

When you push the tag, the release workflow validates the version and runs `make check` before packaging. The DMG filename includes the full version, for example `Mailbell-0.1.0-rc.1-arm64.dmg`. The workflow creates a draft release, because its DMG is ad hoc signed, and records an attestation that it built that DMG from the tag.

To publish, a maintainer with a Developer ID Application certificate runs `Scripts/sign-release.sh v0.1.0-rc.1` on their Mac. It needs Xcode and a `gh` that is signed in with write access. The script:

1. Accepts only a draft whose single file is the DMG, for a tag whose commit is on `main`.
2. Checks the attestation, so it signs only a DMG that the release workflow built from that tag.
3. Shows the repository, commit and identity, and asks before it signs. Pass `--yes` to skip the question.
4. Signs the app with the hardened runtime, then notarizes and staples the app and a new DMG. Only the app is taken from the CI build.
5. Uploads the signed DMG in place of the CI build and publishes the release. Only stable releases update Latest.

Pass `--keep-draft` to stop before publishing. Run the script again without it to publish that same DMG.

The signing key and the notarization credentials stay in that maintainer's keychain and are not stored in GitHub. Save the credentials once with `xcrun notarytool store-credentials mailbell-notary`, or set `NOTARY_PROFILE` to another profile name. If the keychain holds more than one Developer ID Application identity, set `RELEASE_SIGN_IDENTITY`.

## License

MIT
