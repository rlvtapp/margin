# OAuth sign-in (Google and Microsoft)

Google and Microsoft sign in through OAuth 2.0 (authorization code with PKCE). The sign-in page opens in the system's web authentication sheet. The tokens are exchanged directly with the provider and stored in the Keychain. Margin sends Google's to IMAP and SMTP with SASL `XOAUTH2`, or `OAUTHBEARER` where a server offers only that. Microsoft mail goes through Microsoft Graph with the token as a bearer token (see Architecture → Microsoft mail through Graph).

OAuth client ids belong to whoever distributes a build. This repository doesn't ship one. Without an id, Google and Microsoft accounts are offered app passwords instead (Microsoft accounts then can't sign in, because Microsoft has turned off password access).

## Where the ids go

Create `Apps/Config/Margin.local.xcconfig`. Git ignores it.

```
MARGIN_BUNDLE_ID = com.yourdomain.Margin
MARGIN_GOOGLE_CLIENT_ID = 1234567890-abc.apps.googleusercontent.com
MARGIN_MICROSOFT_CLIENT_ID = 00000000-0000-0000-0000-000000000000
```

The build copies them into Info.plist (`MarginGoogleClientID`, `MarginMicrosoftClientID`), and `OAuthClientRegistry.fromInfoPlist()` reads them from there.

## Google

1. In Google Cloud Console, create an OAuth client of type **iOS** (this type also works for macOS apps). Set its bundle id to your `MARGIN_BUNDLE_ID`.
2. The redirect is the reversed client id, `com.googleusercontent.apps.1234567890-abc:/oauth2redirect`. Margin builds it from the id.
3. Scopes: `https://mail.google.com/`, `email` and `profile`; with **Calendar** on (see below), also `calendar.events`, `calendar.freebusy`, `calendar.calendarlist.readonly`, `contacts.readonly` and `contacts.other.readonly`, on the same page.
4. `https://mail.google.com/` is a restricted scope. Testing with up to 100 listed test users works right away. A public release needs Google's verification and a yearly security assessment.

## Microsoft

1. In Microsoft Entra, register an app for **personal Microsoft accounts and any organisational directory**.
2. Add a **Mobile and desktop** platform with the redirect URI `msauth.<your bundle id>://auth`.
3. Add these delegated Microsoft Graph permissions: `Mail.ReadWrite`, `Mail.Send` and `Mail.ReadBasic` (asked at sign-in), `Mail.ReadWrite.Shared` and `Mail.Send.Shared` (asked when a shared mailbox is added; work and school accounts only), plus `offline_access`, `openid`, `email` and `profile`. The extras turned on later (contacts, calendar, rooms, automatic reply) add their own.
4. Microsoft 365 tenants may need an administrator to allow the app.

## Mail and calendar in one sign-in

An account's calendar (with its contacts, which meetings use) is allowed on the same Google or
Microsoft page as its mail, so nobody signs in twice.

- **Adding an account:** the Google and Microsoft sign-in step has a **Calendar** switch, on by
  default. The provider's page then asks for mail and calendar together
  (`OAuthClientRegistry.client(for:alsoAskingFor:)`; Google adds `include_granted_scopes`). The
  first-launch welcome lists each added account as "Mail and calendar" or "Mail".
- **What was granted counts:** people can untick a permission on Google's page. The token answer's
  `scope` is kept (`OAuthTokens.grantedScopes`), and only what it covers is used
  (`OAuthTokens.covers`). Declining the calendar still adds the mailbox, with the calendar off.
- **Kept on the account:** what an account uses beside mail is saved on it (`MailAccount.extras`,
  in `accounts.json`), apart from the tokens. Accounts from before fall back on what their
  tokens were granted (`MailModel.extrasInUse`). Connecting or disconnecting the calendar later
  (Calendar, Contacts, rules, automatic reply) updates it.
- **Signing in again:** asks for everything the account uses, mail and calendar on one page, for
  Google as well as Microsoft. Before, a Google mailbox signed in again for mail only, so its
  calendar stayed on the old, expired sign-in and went missing. The same sign-in now also renews
  the calendar's tokens (`Credentials.useSignIn(_:forAPIs:of:)`).
- **Choosing per account:** before the provider's page opens, Margin asks whether to sign in with
  the calendar: an account that uses it offers **Sign In** or **Sign In Without Calendar**, one
  that doesn't offers **Sign In with Calendar** or **Sign In**. Leaving it out stops using the
  calendar and forgets its tokens; the account's other extras (rules, automatic reply) stay.
- Shared mailboxes sign in for their mail only, as before.

### Calendar-only accounts

A Google or Microsoft account can come into Margin for its calendar alone, its mail staying
elsewhere. Turn **Mail** off when adding it (turning one switch off keeps the other on).

- **Sign-in:** asks for the calendar and contacts only (`APIAccess.calendar`, `.contacts`), never
  for mail, so a Google one doesn't need the restricted Gmail permission. The tokens are the
  account's `api` item; it has no `oauth` mail sign-in.
- **Kept apart:** the account is saved with the mailboxes (`accounts.json`, `MailAccount.calendarOnly`),
  so backups (now with the `api` item) and undoing a restore carry it. iCloud sync keeps them in
  a file of their own (`calendarAccounts`), so an older Margin on another device never takes one
  for a mailbox; its sign-in comes through iCloud Keychain like the others. `MailModel`
  holds it in `calendarAccounts`, not `accounts`, so the inbox, sending, rules, signatures, the
  account column and AI apps' mail tools never see it; asking it for mail fails.
- **Where it shows:** everything that reads calendars uses `calendarSources` (mailboxes, then
  calendar-only accounts): the Calendar's list of calendars, events, suggested times,
  colleagues, new events, contacts, and AI apps' calendar tools (Settings → Connections can hide
  one from AI apps like a mailbox). The welcome lists it as
  "Calendar".
- **An address that's already a mailbox** gets its calendar turned on instead of a second
  account.
- **Declining the calendar** on the provider's page adds nothing and says so.
- **Adding it as a mailbox later** takes the calendar-only account over: one account, the
  calendar's sign-in kept.
- **Turning a mailbox into one:** **Keep Only Calendar…** in the mailbox's menu (Settings →
  Mailboxes), or **Keep Only Calendar** in the sign-in-again prompt. Its mail leaves Margin (it
  stays on the server) along with the mail sign-in and any shared mailboxes opened with it; the
  account keeps its id, colour and calendar (`MailModel.keepOnlyCalendar`). When its calendar
  isn't connected yet, Margin first signs in for the calendar alone; cancelling changes nothing.
  Own Google and Microsoft mailboxes only.
- **On a mailbox's own settings** (General): a **Calendar** section for Google and Microsoft
  mailboxes of your own. **Show this mailbox's calendar** turns it on (the provider's page asks
  for it) or off (contacts, rules and the automatic reply stay connected); it shows how many
  calendars it has, and **Keep Only Calendar…** is there too. Saving the page never undoes a
  calendar turned on or off while it was open (`MailModel.update` keeps `extras`).
- **In Settings:** Settings → Mailboxes lists them under **Calendar only**, with Connect Again…
  and Remove. Adding the account as a mailbox again brings its mail back (see above).
- **Removing:** Disconnect in the Calendar's list removes a calendar-only account with its
  sign-in. Connect Again… signs in to it again.

Tests: `Tests/MailUITests/CalendarOnlyAccountTests.swift`.

Tests: `Tests/MailCoreTests/OAuthScopeTests.swift`, `Tests/MailUITests/SignInAgainTests.swift`.

## Refreshing tokens without flooding the provider

Access tokens last about an hour. When one runs out, everything that needs it (each mail
connection, contacts, calendar, pictures, push) used to ask for a new one at the same moment,
and to ask again straight after a failure. Microsoft reads that as a loop, answers
`AADSTS50196` ("client request loop") and refuses every sign-in for the account for a while,
which showed as "Sign-in was refused" on Outlook mailboxes and as "Offline" on a phone using
the same account.

`KeychainCredentials.refreshed(_:key:with:)` is now the one way to refresh:

- **One request.** Callers that need the same new token (same account and kind) wait for the
  one request already out.
- **A pause after failure.** A failed refresh isn't repeated straight away; callers get the
  same error back until the pause is over: 15 seconds for no connection, a minute for anything
  unknown, six minutes for a request loop (shown as "Microsoft asked Margin to wait a few
  minutes…"), fifteen for a sign-in that's no longer valid.
- **Signing in again lifts the pause** (`forgetPauses(for:)`).
- **The newest refresh token is the one kept.** Microsoft sends a new refresh token with every
  token it hands out, also the ones fetched for notifications and the profile, and may stop
  honouring older ones (`AADSTS70000`, "scopes … unauthorized or expired"). Whichever request
  brought it, the mail sign-in in the Keychain takes the newest (`keepNewestRefreshToken`).
- **When the sign-in really is spent**, the mailbox offers "Sign in again" (see Architecture →
  Signing in again); nothing has to be removed.

When every account fails to refresh, the list's status line says "Offline" only if the network
was the reason; a refused sign-in says "Couldn't sign in" (`MailModel.refusalNote`), and each
mailbox shows what its server said.

People's pictures are fetched two at a time (`ContactPictures`), and a lookup that couldn't be
made isn't remembered as "has no picture".

Tests: `Tests/MailCoreTests/TokenRefreshTests.swift`.
