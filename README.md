# Catbird

Catbird is a Bluesky and AT Protocol client for iPhone, iPad and Mac. It supports custom feeds, threads, multi-account switching and standard Bluesky direct messages. On accounts whose Personal Data Server (PDS) supports AT Protocol Spaces, Catbird also provides end-to-end encrypted Messaging Layer Security (MLS) conversations, group invite links, private encrypted Circles and encrypted message-history backups.

## Features and architecture highlights

- **Feeds, discovery and appearance**: Choose topics and feeds during onboarding, preview feeds before pinning them, and switch among Light, Dim and True Black themes with Dynamic Type and user font controls. A 3D RealityKit Gray Catbird mascot appears on sign-in and loading surfaces alongside selectable 3D app icon styles.
- **End-to-end encrypted chat and Partridge backups**: Encrypted conversations run on `CatbirdMLSCore` (Rust `catbird-mls` via UniFFI, OpenMLS `0.10.0-rc.1` hybrid post-quantum ciphersuite `0x0010` `MLKEM768X25519`) with per-account SQLCipher storage. Encrypted MLS conversations and standard Bluesky direct messages remain strictly separate; Catbird never silently falls back or cross-routes messages between them. Signing out retains per-account encrypted chat databases on device rather than wiping local history. Accounts with a Partridge backup (`blue.catbird.partridge.*`, Catbird's encrypted message-history archive protocol, formerly Labyrinth) can pair additional devices over a post-OAuth hybrid post-quantum QR handoff or restore history with a configured recovery method.
- **Private encrypted Circles**: Limit a post's audience to an invited group on Spaces-capable accounts that granted the Circle permission (`blue.catbird.circle`), which a new sign-in requests. Catbird also renders sandboxed Web Tiles in feeds, quotes and chat.
- **Anti-spam and thread integrity**: Hydrates and surfaces Catbird anti-spam labels across profiles, notifications and threads, shields notifications against automated-funnel and spam-labeled activity before presentation, and guards thread assembly against self-URI cycles.

## Build the Apple app

The app targets iOS and iPadOS 18 or later and macOS 15.6 or later. To match the iOS and macOS CI builds, use Xcode 27.1 with its Metal Toolchain component. Liquid Glass controls require iOS or macOS 26 or later. All Xcode targets build with `ENABLE_USER_SCRIPT_SANDBOXING = YES`.

1. Place the `Catbird` checkout next to `Petrel` (AT Protocol Swift SDK), `PetrelCatbird` (Catbird lexicon overlay) and `CatbirdMLSCore` (Swift wrapper around the Rust MLS core). Xcode resolves these three packages by relative path alongside local packages under `Packages/` (`CatbirdDependencies`, `CatbirdShared`, `CatbirdMacros` and `CatbirdStoryCanvas`). From the `Catbird` repository, print the required sibling revisions:

   ```sh
   python3 scripts/verify_ios_ci_dependencies.py manifest
   ```

   Use each package’s `revision` from the [dependency manifest](.github/ci/ios-dependencies.json) for the sibling checkouts. When Petrel also has a `publishedRevision`, the package wrappers use it to verify their published dependencies. The manifest pins the public `CatbirdMLSFFI.xcframework` binary separately by version (`v1.5.48`) and SHA-256 checksum. The Swift wrapper can have newer source changes than that binary.
2. Select Xcode 27.1 as the active developer directory. If the Metal compiler is missing, run `xcodebuild -downloadComponent MetalToolchain`.
3. From the `Catbird` directory, build the app with the same sibling package mode as CI:

   ```sh
   CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild \
     -project Catbird.xcodeproj -scheme Catbird \
     -destination 'generic/platform=iOS Simulator' build
   ```

   To run interactively, open `Catbird.xcodeproj`, choose the **Catbird** scheme and an installed iPhone, iPad or Mac destination, then choose **Product > Run**.
4. For a Release build at the shipped size, add `-configuration Release -xcconfig ReleaseDeadStrip.xcconfig`. [ReleaseDeadStrip.xcconfig](ReleaseDeadStrip.xcconfig) explains the settings. The GitHub release workflows pass the same argument. Xcode Cloud can't take one, so its workflow needs a custom environment variable: `XCODE_XCCONFIG_FILE` set to `/Volumes/workspace/repository/ReleaseDeadStrip.xcconfig`. The [post-clone hook](ci_scripts/ci_post_clone.sh) warns when the variable is missing and stops the build when it names another file.
5. Verify UI and design-system compliance locally with `./scripts/design_lint.sh` (or `./scripts/design_lint.sh --diff`) and the visual QA catalog runner `./scripts/visual-qa/screen-wall.sh`.

## Contributor guides

- [Contribution and testing guide](CONTRIBUTING.md)
- [Profile the Mac timeline offline](scripts/perf/mac-feed.md)
- [Architecture, design system and repository rules](AGENTS.md)
- [Encrypted messaging in the Apple app](Catbird/Features/MLSChat/MLS_README.md)
- [Notification service extension](NotificationServiceExtension/README.md)
- [Circles capability gating](docs/circles-capability-gating.md)
- [Security policy](SECURITY.md)
