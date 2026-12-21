# Mailbell

<p align="center">
  <img src="Resources/logo.png" alt="Mailbell logo" width="128">
</p>

<p align="center">
  <a href="https://github.com/samzong/mailbell/releases/latest">
    <img src="https://img.shields.io/badge/Download%20Latest%20Release-28a745?style=for-the-badge&labelColor=28a745" alt="Download latest release">
  </a>
</p>

<p align="center">
  Minimal macOS menu bar notifier for Gmail.
</p>

<p align="center">
  <a href="https://github.com/samzong/mailbell/releases"><img src="https://img.shields.io/github/v/release/samzong/mailbell" alt="Release"></a>
  <a href="https://github.com/samzong/mailbell/blob/main/LICENSE"><img src="https://img.shields.io/github/license/samzong/mailbell" alt="License"></a>
</p>

Mailbell is a **local notification bridge**, not an email client. It signs in with Google, keeps a lightweight Gmail IMAP IDLE connection on your Mac, shows native notifications for new inbox mail, and opens Gmail in your browser when you want to read.

## Features

- Menu bar status for one or more Gmail accounts
- Near-instant new-mail alerts via IMAP IDLE (no content polling loop)
- Native macOS notifications with sender and subject
- Opens Gmail Web in your chosen browser when you click a notification
- OAuth tokens stored in the macOS Keychain on your machine
- No cloud relay service; mail data stays between your Mac and Google

## Install

The DMG requires a Mac with Apple silicon and macOS 13 (Ventura) or later.

1. Download the arm64 DMG from [Releases](https://github.com/samzong/mailbell/releases/latest).
2. Open the DMG and drag Mailbell to Applications.
3. Open Mailbell and choose **Add Google Account**. Complete sign-in in your browser. The download includes the Google desktop OAuth client.

Mailbell v0.0.4 shows the sender and subject. Builds from the main branch also support optional message previews and inbox counts.

If macOS blocks the download, see [Apple’s guidance](https://support.apple.com/en-us/102445). You can also [build Mailbell from source](https://github.com/samzong/mailbell#build-and-run).

## Google OAuth setup for source builds

For your own build, create a Desktop OAuth client in Google Cloud Console. Follow the [configuration instructions](https://github.com/samzong/mailbell#google-sign-in) before you build.

For OAuth application domain fields, use this site:

| Field | URL |
| --- | --- |
| Application home page | https://mailbell.samzong.me/ |
| Privacy policy | https://mailbell.samzong.me/privacy.html |
| Terms of service | https://mailbell.samzong.me/terms.html |

## What Mailbell does not do

- No mailbox UI, message body viewer, or compose/reply/archive flows
- No third-party server that stores your mail or tokens
- No replacement for Gmail Web for reading and managing mail

## Source and license

- Source: [github.com/samzong/mailbell](https://github.com/samzong/mailbell)
- License: [MIT](https://github.com/samzong/mailbell/blob/main/LICENSE)