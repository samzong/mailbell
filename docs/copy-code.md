# Copy Code

The **Copy Code** notification action copies a one-time sign-in code to the clipboard. The finder is `VerificationCode` in `Sources/Mailbell/Notify`. This page describes its rules. The word lists live in `VerificationCode+Wording.swift`; the words below are examples.

## Principle

A wrong code is worse than no button. The finder reads a few common layouts and gives up on anything unclear. A missing button costs one click on the notification. A wrong number costs a failed sign-in.

A message gets the button only when all of these hold:

1. Exactly one number in the message may be a code.
2. One of the three layouts below ties that number to a code word.
3. The sentence with the code talks about signing in, or the subject names a sign-in code.

## What a code is

A code is 4 to 8 ASCII digits, or two equal groups of 3 or 4 digits (`482 913`, `4829-1375`). A year from 1900 to 2099 is not a code. A code with letters is never offered whole; see the known limits for a number with letters after it.

The code words are `code`, `passcode`, `OTP`, `PIN` and `one-time password`. A PIN or passcode must be one-time, temporary or for verification (`one-time PIN`, `verification PIN`), because many are permanent.

## The three layouts

| Layout | Example | Extra conditions |
| --- | --- | --- |
| After a label | `Your verification code is 482913.` `Security code: 482 913` | The word before the code word must name a sign-in code, such as `your`, `verification` or `security`. The number must end its clause, or a word such as `and`, `which` or `valid` must follow. |
| Before the code word | `482913 is your Example verification code` | The sentence must end at the code word, or with `for` and a name. At most four words between `is your` and the code word. The word before the code word must not name another kind of code, such as `tracking` or `order`. |
| Alone below an introduction | `Enter this code to sign in:` then `482913` on the next line | Plain text only. The line above must be a sentence or a label that ends with `:` or `is`, not a short header such as `Verification code`. In HTML every table cell is a line, so the cell below a `Verification code` header may hold another value. |

## Sign-in wording

The sentence that holds the code must talk about signing in or proving who you are: whole words such as `sign in`, `verification`, `log in`, `one-time`, `reset your password` or `2FA`, or `security code` after a word such as `your` in a mail that names no card. A code alone on its line, or after its own short label (`Your code: 482913`), may use the line above; with a label, that line must also say `code`.

A subject that names a sign-in code (`Your sign-in code`, `Example verification code`) counts for every code in the text. The first line of the text does the same for a code in the subject. Sign-in words in another sentence, such as a footer, and words in a link do not count for a code in the text.

## When the button is left out

The whole message:

- The subject starts as a reply, a forward or an automatic reply (`Re:`, `[EXT] Fwd:`, `Automatic reply:`).
- The subject or text looks like an offer (`discount`, `20% off`, `free shipping`).
- The fetch limit may have cut the text near the code, or the subject holds an undecoded header word.

A second number or code:

- Another number may also be a code, also in quoted mail or a signature below the reply. This covers layouts the finder does not read, such as a number glued to a mark, split over HTML elements or table cells, or spaced digit by digit.
- The message holds a code with letters where a code would be (`Your code: XK4P9`), also in quoted mail.
- The number may continue: another number or a group of capitals and digits follows on the line, or on the next or previous line (`4829` above `1375`).

The number itself:

- The words before it report a failure (`Unable to sign in, code: 4001`).
- It is a sample (`123456`, `For example: 482913`), one repeated digit, or inside a quotation.
- It touches a letter or symbol (`482913px`), or is part of a link.

## What is read

- The first 500 characters of the subject.
- With message previews on, the fetched text part: at most 4096 encoded bytes. Quoted mail, signatures and forwarded messages are cut off first, but numbers after the cut still count as a second number.
- For codes, HTML is read with every tag as a gap, so `<b>482913</b><i>10 min</i>` is never one number. The displayed preview keeps its own rules.
- With previews off, or when the preview is unavailable, only the subject is read.

## Clipboard and privacy

The code is written with `org.nspasteboard.ConcealedType`, which asks clipboard managers not to record it, and for the current host only, which keeps it off Universal Clipboard. The action needs an unlocked Mac. The bundled app does not log or store the code: it lives in the notification that macOS holds, and in the clipboard after a click.

## Known limits

- English wording only.
- A permanent code that a mail words like a one-time code is offered.
- Codes with letters, and codes in layouts other than the three above, get no button.
- In HTML mail, a code alone in its own block below its introduction gets no button.
- A subject that only names a brand (`482913 is your Example code`) needs previews on, unless it also has a sign-in word.
- A phone number or a second number near the code removes the button.
- A number with letters after a mark other than a hyphen (`4829/ABCD`) is offered without the letters.
- A number in a layout the finder does not know at all (`482.913`, unequal groups) neither gets a button nor counts against another number.
- Quoted mail in other languages without a common marker may be read as the sender's own text.
