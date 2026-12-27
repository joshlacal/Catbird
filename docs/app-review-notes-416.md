# App Review notes

## Account deletion (Guideline 5.1.1(v))

An account can be permanently deleted inside the app:

1. Tap the **profile picture** in the top-right corner of Home, then **Settings**.
2. Under **Your Account**, tap **Account**.
3. Tap **Delete Account**, the last account action.
4. Scroll to **Delete Account Permanently**. Enter the account password, plus the sign-in code if two-factor authentication asks for one, and tap **Send Email Confirmation Code**.
5. Enter the 10-character code from the email and tap **Permanently Delete Account**. Tap **Permanently Delete Account** again to confirm.

Searching Settings for "Delete Account" opens the same place. If a hosting provider does not support deletion from the app, **External Hosting Provider Fallback** on the same screen opens the provider's account page.

Note: **Erase Catbird Data** removes Catbird-held server and local device data (including MLS/Circle keys), **Deactivate Account** temporarily hides the profile, and **Delete Account** initiates permanent provider account deletion.

## User-Generated Content Moderation (Guideline 1.2)

- **Public Bluesky posts & profiles**: Report, Mute, and Block actions route through Bluesky moderation services (`com.atproto.moderation.createReport`).
- **Private Encrypted Circles & MLS Chat**: Reports from `CircleReportView` and `MLSReportSpamSheet` submit `com.atproto.moderation.createReport` to Catbird's first-party moderation intake service (`did:web:api.catbird.blue#atproto_labeler`), keeping private Circle/MLS metadata off public Bluesky AppViews. Public Bluesky actions (`Pin to Profile`, `Bookmark`, `Hide Post`, `Add Author to List`, `Edit Interaction Settings`, `View Labels`) are disabled on private Circle posts.

## Encrypted chat and Circles

- **Permissions:** Signing in asks for every permission the app can use, including encrypted chat and Circles where the account's server supports them. The server's own sign-in page lists them for approval. A server that refuses the full list is asked for a shorter one.
- **Encrypted chat:** On by default. Catbird first shows a one-time introduction with **Continue** and **Not now**. Until the user continues, it creates no chat keys, registers no device and sends or receives no encrypted messages. It only checks whether the account's server supports the feature. **Settings** > **Messages** > **Encrypted Chat** turns it off at any time.
- **Circles:** Appear when the account's server supports them. An account that signed in before Circles were part of sign-in can add them with **Enable Circles** in **Settings** > **Account**. Catbird creates a Circle only when the user makes one.
- Encrypted chats and standard Bluesky direct messages stay separate. A message is never moved from one to the other.

## Privacy Manifest & Entitlements

- `NotificationServiceExtension/PrivacyInfo.xcprivacy` declares `NSPrivacyAccessedAPICategorySystemBootTime` (`35F9.1`) alongside `NSPrivacyAccessedAPICategoryUserDefaults` (`CA92.1`, `1C8F.1`) and `NSPrivacyAccessedAPICategoryFileTimestamp` (`C617.1`).
- Release `Catbird.entitlements` excludes debug-only memory-tagging soft-mode entitlements (`audit_entitlements.sh` enforced).

## OS Compatibility

- Tested on iOS 26.2 / 26.3 and iOS 27 Simulator; minimum deployment target iOS 18.0.
