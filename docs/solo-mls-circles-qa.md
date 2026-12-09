# Solo Pre-Release QA Runbook: Encrypted MLS Chat & Encrypted Circles

Run this checklist before shipping an encrypted messaging or Circles release without needing a second person. Every command below works solo from this workspace using your connected devices, local simulators, and `BIRDaemon`.

> **Coordination rule:** Gate heavy `cargo`, `xcodebuild`, `gradle`, and simulator runs through `ctl run --slot <slot> -- ...` so concurrent agents don't contend for build locks or disk headroom.

---

## 1. Fast Automated Regression Gate (Rust + iOS Unit Tests)

Run the core Circles FFI crypto/enrollment tests in `catbird-mls` (apply the `CMAKE_POLICY_VERSION_MINIMUM=3.5` workaround for `audiopus_sys` on CMake 4.x):

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel/catbird-mls
CMAKE_POLICY_VERSION_MINIMUM=3.5 \
  ctl run --slot cargo -- cargo test --test circles_ffi
```

Run the targeted iOS unit test suites covering Encrypted Circles enrollment/eligibility, MLS pending send/retry & `RecipientNotReady`, and invite link routing/Smart Split:

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel
ctl run --slot xcode -- xcodebuild test \
  -project Catbird/Catbird.xcodeproj \
  -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:CatbirdTests/CircleManagementViewModelTests \
  -only-testing:CatbirdTests/MLSPendingSendTests \
  -only-testing:CatbirdTests/MLSInviteLinksAndSmartSplitTests \
  -only-testing:CatbirdTests/ChatComposerHitTestingTests \
  -only-testing:CatbirdTests/ChatComposerEditorMetricsTests
```

Verify design system compliance on touched SwiftUI/UIKit files:

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel/Catbird
./scripts/design_lint.sh --diff
```

---

## 2. Automated Multi-Client MLS E2E Scripts (Simulators & Replay)

Run the workspace's scripted multi-simulator MLS scenarios (1:1 direct chat and 3+ simulator group flows including epoch catch-up and adversarial cases):

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel

# 1:1 encrypted chat lifecycle (create, send, receive, ack/read, reconnect)
ctl run --slot sim -- ./scripts/e2e_mls_chat.sh

# 3+ simulator encrypted group scenarios (welcome, add/remove, concurrent commits)
ctl run --slot sim -- ./scripts/e2e_mls_group.sh
```

For protocol-level delivery-service integration tests and team-replay verification:

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel/mls-ds
CMAKE_POLICY_VERSION_MINIMUM=3.5 \
  ctl run --slot cargo -- cargo test -p e2e-tests
```

---

## 3. Always-On Automated Peer (`BIRDaemon`)

When you want a live remote MLS participant to respond to 1:1 chats, join encrypted groups, and test offline catch-up directly from your iPhone without switching accounts:

```bash
cd /Users/joshlacalamito/Developer/Catbird+Petrel/BIRDaemon
CMAKE_POLICY_VERSION_MINIMUM=3.5 \
  ctl run --slot cargo -- cargo run --release
```

Verify from your iPhone:
1. Start a 1:1 encrypted chat with the `BIRDaemon` account and confirm round-trip delivery + read state.
2. Create an encrypted group with `BIRDaemon` included via direct invite and confirm Welcome delivery + reply.
3. Put the iPhone in Airplane Mode briefly while `BIRDaemon` sends messages, then reconnect and confirm clean catch-up without epoch divergence.

---

## 4. Live Cross-Device Solo Matrix (iPhone + Android Moto G + Catmos)

Use two owned accounts simultaneously across physical devices and desktop so every cross-platform wire path is exercised end-to-end:

- **Account A:** Physical iPhone (USB)
- **Account B:** Physical Android Moto G (USB) — and optionally **Catmos** desktop (`cd catmos && npm run tauri dev`) or **Catmos CLI** (`cd catmos-cli && CMAKE_POLICY_VERSION_MINIMUM=3.5 cargo run`) as a second device on Account A or Account C.

Invoke the `/test` skill from chat to build, deploy, and capture synchronized logs across both phones:

```text
/test ios android
```

The `/test` run automatically inspects captured logs for epoch mismatches, decrypt failures, delivery latency, and SSE/WebSocket drops.

---

## 5. Manual Pre-Release Verification Scenarios

Run these targeted checks during your live `/test ios android` pass:

### A. Encrypted Circles Creation & Enrollment Gate (#26)
1. **Unenrolled account (`archiveEstablished == false`):** Open **New Circle**. Confirm the **Encryption** section explains that Encrypted Chat Backups are needed (instead of falsely displaying the green *End-to-end encrypted* badge and failing on member check) and offers **Set Up Encrypted Backups**.
2. **Establish archive:** Tap **Set Up Encrypted Backups**, complete setup, dismiss the sheet, and confirm **New Circle** refreshes immediately to show **End-to-end encrypted**.
3. **Create & post:** Select Account B (enrolled), create the encrypted Circle, publish a post, and verify Account B decrypts and reads it on Android/Catmos.
4. **Upgrade plaintext Circle:** Open an existing plaintext Circle's **Circle Settings** → verify the backup setup CTA when unenrolled, and verify **Upgrade to encrypted** completes cleanly once enrolled.

### B. Encrypted Group Creation, Invite Links & Bluesky DM Share (#28, #29)
1. **Solo / scoped-invite group creation:** Create an Encrypted Group selecting a contact routed to a private invite link (or 0 contacts).
2. **Copy Link & Share Sheet:** Inside **Send Invite Link** (and the in-thread **Invite People** banner and **Chat Info → Invite Link**), verify:
   - **Copy Link** (and per-contact **Copy** when Bluesky DMs are closed) copies the full `https://catbird.blue/join#...` URL, flips button state to **Copied**, and displays the confirmation toast.
   - **Share** opens the iOS Share Sheet cleanly over the sheet.
   - **QR** renders a scannable QR code and its **Copy Invite Link** / **Share Invite Link** buttons both work.
3. **Send via Bluesky DM:** Verify sending to a contact whose Bluesky DMs are open (or with an existing 1:1 DM) delivers the invite card cleanly with intact `#fragment` link facet; verify contacts with closed Bluesky DMs clearly explain why and offer **Copy Invite Message** / **Copy**.
4. **Waiting-for-members & Retry delivery:**
   - Open the newly created group *before* Account B redeems the invite link. Confirm the composer shows *"Waiting for someone to join…"* (preventing doomed `RecipientNotReady` sends) and any failed message displays the specific failure reason beneath *"Not delivered"*.
   - Redeem the invite link on Account B (Android/Catmos). Confirm Account A's banner clears, composer unlocks, and both new sends and tapping **Retry** on any previously failed message deliver cleanly.

### C. UI & Copy Checks (#27, #30)
1. Open an empty 1:1 encrypted chat and confirm the empty state reads **"Messages are end-to-end encrypted."** (without *"and the first one is yours"*).
2. Confirm the Messages composer pill's circular `+`, `mic`, and `arrow.up` buttons (and voice recording/preview controls) sit cleanly inside the glass pill with balanced icon proportions and comfortable tap targets, and that Messages navigation bar toolbar icons match system Liquid Glass proportions.
