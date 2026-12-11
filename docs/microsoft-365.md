# Microsoft 365 sign-in

Mail & Minute reads and sends mail and manages the calendar through Microsoft Graph, with delegated permissions of the signed-in person. It is a public client: the app contains no secret, and there is no Mail & Minute server. The Mac talks only to `login.microsoftonline.com` and `graph.microsoft.com`.

## How sign-in works

1. **Konto verbinden → Mit Microsoft anmelden** opens Microsoft's sign-in page in the macOS web authentication session. macOS uses the default browser if it supports these sessions, otherwise Safari, and first asks whether Mail & Minute may use `login.microsoftonline.com` to sign in.
2. Microsoft handles the password, multifactor authentication, Conditional Access and consent. An account that is already signed in to the browser appears in Microsoft's account picker.
3. Microsoft returns an authorization code to `msauth.org.mailminute.app://auth`. Mail & Minute accepts the callback only for the request it started (`state`) and redeems the code with its PKCE verifier (S256).
4. The access token stays in memory. The refresh token is stored in the login keychain. Signing out removes it together with the local mail cache.

[Authorization code flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) · [RFC 8252: OAuth 2.0 for native apps](https://www.rfc-editor.org/rfc/rfc8252)

## Permissions

All permissions are delegated Microsoft Graph permissions. Mail & Minute can only access what the signed-in person can access.

| Permission | Used for |
| --- | --- |
| `Mail.Read` | Inbox list, message bodies and incremental inbox sync |
| `Mail.Send` | New messages and replies |
| `Calendars.ReadWrite` | Week agenda, meetings with guests and rooms, replies to invitations, room availability |
| `offline_access` | Staying signed in without a new sign-in for every launch |
| `openid`, `profile` | Showing which account is connected |

The registration lists exactly these permissions. The app requests the same set at sign-in.

## For IT administrators

Whether people can approve Mail & Minute themselves depends on your organization's consent settings. Many organizations require an administrator to approve access to mail and calendars, especially for apps without a verified publisher. If Microsoft refuses a sign-in for that reason, Mail & Minute offers to copy an approval link.

- **Approve for the organization.** Open the approval link as an administrator. Microsoft lists the permissions above and shows a blank page after approval. The link becomes available here once the project registration is published. Its form is `https://login.microsoftonline.com/organizations/v2.0/adminconsent?client_id=<client ID>&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default&redirect_uri=https%3A%2F%2Flogin.microsoftonline.com%2Fcommon%2Foauth2%2Fnativeclient`. An administrator can also sign in to Mail & Minute and choose to consent on behalf of the organization. [Microsoft admin consent](https://learn.microsoft.com/en-us/entra/identity-platform/v2-admin-consent)
- **Manage access.** After approval, Mail & Minute appears under **Enterprise applications** in the Microsoft Entra admin center. There you can require user assignment, review sign-ins, or delete the app to revoke access. [Manage consent](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/manage-app-consent-policies)
- **Conditional Access** applies to every sign-in. On managed Macs, the Microsoft Enterprise SSO plug-in can extend single sign-on to apps that don't use MSAL if their bundle identifier is on its allow list. The bundle identifier is `org.mailminute.app`. Device-based policies have not been tested with Mail & Minute yet. [Enterprise SSO plug-in](https://learn.microsoft.com/en-us/entra/identity-platform/apple-sso-plugin)

## Use your own registration

Use your own registration for development in a test tenant, or if your organization wants to own the registration.

1. In the Microsoft Entra admin center, open **App registrations → New registration**. Choose a single-tenant or a multitenant registration for organizational accounts.
2. Add the redirect URI `msauth.org.mailminute.app://auth` for the platform **Public client/native (mobile & desktop)**.
3. Under **API permissions**, add the delegated Microsoft Graph permissions from the table above. You can remove `User.Read`, which Mail & Minute doesn't use. Optionally grant admin consent for your tenant.
4. In Mail & Minute, choose **Konto verbinden**. If the app already contains the project registration, turn on **Eigene App-Registrierung verwenden**. Enter the application (client) ID. For a single-tenant registration, also enter the directory (tenant) ID.

**Allow public client flows** can stay off. Mail & Minute doesn't use the device code flow.

## The project registration

This section is for maintainers. Anyone can use it to check how the published registration is configured.

| Setting | Value |
| --- | --- |
| Name | Mail & Minute |
| Supported account types | Accounts in any organizational directory (multitenant) |
| Platform | Mobile and desktop applications |
| Redirect URIs | `msauth.org.mailminute.app://auth` for sign-in, `https://login.microsoftonline.com/common/oauth2/nativeclient` as the page administrators return to after approval |
| Allow public client flows | No |
| API permissions | The delegated Microsoft Graph permissions above, nothing else |
| Client secrets and certificates | None |
| Homepage URL | https://github.com/tobymarks/mail-and-minute |

After the registration exists, set `MicrosoftRegistration.clientID` in [MicrosoftIdentity.swift](../Sources/MailMinuteAccount/MicrosoftIdentity.swift) and publish the approval link in the section for IT administrators. The redirect URI contains the bundle identifier from [Info.plist](../Scripts/Info.plist). Change them together.

The registration's home tenant should be controlled by the project, not by an employer. For live tests, a licensed Exchange Online mailbox and a room mailbox in the same tenant are enough. Room mailboxes don't need a license. Before a broad release, verify the publisher so that consent prompts show who publishes the app. [Publisher verification](https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview)
