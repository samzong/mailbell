# Privacy Policy

**Last updated:** December 21, 2026

Mailbell ("the app") is a macOS menu bar application published by [samzong](https://github.com/samzong). This policy describes what data the app handles and how.

## Summary

Mailbell runs on your Mac. It connects directly to Google (OAuth and Gmail IMAP) to detect new inbox mail and show local notifications. The app does not operate a separate cloud service that stores your email, credentials, or notification history.

## Data the app processes

### On your Mac (local only)

Mailbell stores access and refresh tokens in the macOS Keychain. The packaged app includes the desktop OAuth client configuration in its Info.plist.

- **Account email addresses**, connection/checkpoint state, and non-secret UI preferences — stored in app preferences (`UserDefaults`)
- **Message headers** used for notifications: sender, subject, date, and identifiers needed to open the thread in Gmail Web — fetched over IMAP when new mail arrives; not written to a remote Mailbell server. Mailbell also reads the `Authentication-Results` and `DKIM-Signature` headers to check whether GitHub signed the sender and subject. It uses the subject to open the pull request or issue.

The v0.0.4 download does not include the GitHub action, message previews, or inbox counts. These features are available in builds from the main branch.

- **Message previews** are off by default. If you turn them on, Mailbell adds `Content-Type`, `MIME-Version`, and `Content-Transfer-Encoding` to the header request. It reads up to 4 KB from a text part of each new message. Mailbell also reads the message structure, which can include attachment names, types, and sizes. With previews on, Mailbell can use those headers and the same 4 KB to open a specific GitHub comment or review. It does not fetch more text for this action. Mailbell does not save previews. macOS can retain them in Notification Center.
- **Inbox counts** for the optional menu bar counter: unread and total message numbers read over IMAP; kept in memory only

### Sent to Google (by design)

- OAuth sign-in and token refresh (Google identity and token endpoints)
- IMAP over TLS to `imap.gmail.com` using XOAUTH2, scoped as `https://mail.google.com/`

Google processes this data under [Google's Privacy Policy](https://policies.google.com/privacy). Mailbell does not control Google's retention or use of data on their systems.

### Not collected by Mailbell

- No Mailbell-operated account database or analytics backend
- No sale of personal data
- No downloads of email attachments for notifications
- Mailbell does not upload message bodies or attachments for notifications.
- No logging of OAuth codes, refresh tokens, client secrets, or raw message bodies in app logs

## Notifications

macOS delivers notifications through **User Notifications** on your device. Your system settings control whether the sender, subject, and optional preview appear on the Lock Screen. Mailbell does not send notification payloads to a third-party push provider. When a new message holds one clear one-time code, the notification carries that code for the **Copy Code** button. With previews on, the code can come from fetched text that the notification does not show. Mailbell writes the code to the clipboard only when you click the button, marks it so clipboard managers can skip it, and keeps it off Universal Clipboard.

## Third parties

- **Google** — authentication and Gmail IMAP
- **GitHub** receives the request when you select **Open in GitHub**, download a release, or visit this website.

There is no default integration that shares your mail content with other third parties.

## Your choices

- **Remove** requests deletion of the account’s tokens from the Keychain. If deletion fails, tokens can remain after the account disappears from Mailbell.
- **Revoke access** — you can revoke the app's Google access in your [Google Account security settings](https://myaccount.google.com/permissions)
- **Uninstall** — remove the app from Applications; remove Keychain items and preferences if you want to clear local state

## Children

Mailbell is not directed at children under 13, and we do not knowingly collect personal information from children.

## Changes

We may update this policy when the app's data practices change. The "Last updated" date at the top will change accordingly. Continued use after an update means you accept the revised policy.

## Contact

Questions about this policy: open an issue at [github.com/samzong/mailbell](https://github.com/samzong/mailbell/issues).