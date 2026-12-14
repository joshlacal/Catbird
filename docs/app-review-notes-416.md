# App Review Notes — Catbird Build 416

## Account Deletion Path (Guideline 5.1.1(v))

Catbird provides an in-app permanent account deletion initiation flow reachable in 4 taps from the signed-in Home screen (or directly via Settings search for **"Delete Account"**):

1. Tap the **profile avatar** in the top-left toolbar → **Settings**.
2. Tap **Account** (under **Your Account**).
3. Tap **Delete Account** in the account actions section.
4. Enter your account password and tap **Send Email Confirmation Code**, enter the 10-character code, and tap **Permanently Delete Account** (or use **Continue Account Deletion** / **Manage Account** under External Hosting Provider Fallback) and confirm.

Note: **Erase Catbird Data** removes Catbird-held server and local device data (including MLS/Circle keys), **Deactivate Account** temporarily hides the profile, and **Delete Account** initiates permanent provider account deletion.

## User-Generated Content Moderation (Guideline 1.2)

- **Public Bluesky posts & profiles**: Report, Mute, and Block actions route through Bluesky moderation services (`com.atproto.moderation.createReport`).
- **Private Encrypted Circles & MLS Chat**: Reports from `CircleReportView` and `MLSReportSpamSheet` submit `com.atproto.moderation.createReport` to Catbird's first-party moderation intake service (`did:web:api.catbird.blue#atproto_labeler`), keeping private Circle/MLS metadata off public Bluesky AppViews. Public Bluesky actions (`Pin to Profile`, `Bookmark`, `Hide Post`, `Add Author to List`, `Edit Interaction Settings`, `View Labels`) are disabled on private Circle posts.

## Optional Encrypted Chat & Circles (Swan / AT Protocol Spaces)

- Encrypted MLS Chat and Encrypted Circles are **opt-in**. Fresh sign-in makes zero unsolicited Spaces, Circle, or MLS network calls or key uploads until the user explicitly opens Chat or opts into Circles.
- Opting into encrypted Circles or encrypted backups on a Spaces-capable host (such as Swan) presents the provider's Terms of Service and Privacy Policy consent step before activating private Space storage.

## Privacy Manifest & Entitlements

- `NotificationServiceExtension/PrivacyInfo.xcprivacy` declares `NSPrivacyAccessedAPICategorySystemBootTime` (`35F9.1`) alongside `NSPrivacyAccessedAPICategoryUserDefaults` (`CA92.1`, `1C8F.1`) and `NSPrivacyAccessedAPICategoryFileTimestamp` (`C617.1`).
- Release `Catbird.entitlements` excludes debug-only memory-tagging soft-mode entitlements (`audit_entitlements.sh` enforced).

## OS Compatibility

- Tested on iOS 26.2 / 26.3 and iOS 27 Simulator; minimum deployment target iOS 18.0.
