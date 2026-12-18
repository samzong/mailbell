# Third-Party Notices

This project includes code and architectural patterns adapted from the following
open-source software:

## martonpaulo/mailbell

- Source: https://github.com/martonpaulo/mailbell
- License: MIT
- Copyright (c) 2026 Marton Paulo

Adapted patterns include:
- One-shot `NWConnection` connect cancellation (`PendingConnectContinuation`)
- IMAP UID sequence compression/batching (`IMAPUIDSequence`) and trailing-line
  `FETCH` attribute parsing
- `Keychain` in-place `SecItemUpdate`, `LAContext.interactionNotAllowed`, and
  single-item `.session` `TokenStore`
- Bundle-derived identity helpers (`AppIdentity`)
- Generation-guarded monitor lifecycle and single-retry `authFailed` refresh
  handling (`MailMonitor`)
