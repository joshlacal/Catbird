# Catbird

Catbird is a Bluesky and AT Protocol client for iPhone, iPad and Mac. You can discover feeds, publish posts, switch accounts and use standard Bluesky direct messages. On supported accounts, Catbird also offers encrypted conversations, group invite links, private Circles and encrypted history backups.

## Explore the app

- Choose topics and feeds during onboarding, preview a feed before adding it, and switch among light, dim and true-black appearances.
- Start an encrypted group or invite people with a join link. Group administrators can review join requests. An account with a Labyrinth backup can restore message history with its configured recovery method.
- Use private Circles to limit a post’s audience on supported accounts. Catbird also displays sandboxed Web Tiles in feeds, quotes and chat.

## Build the Apple app

The app targets iOS and iPadOS 18 or later and macOS 15.6 or later. To match the iOS and macOS CI builds, use Xcode 27.1 with its Metal Toolchain component. Liquid Glass controls require iOS or macOS 26 or later.

1. Place the Catbird checkout next to `Petrel`, `PetrelCatbird` and `CatbirdMLSCore`. Xcode resolves these three packages by relative path. From the Catbird repository, print the required checkout revisions:

   ```sh
   python3 scripts/verify_ios_ci_dependencies.py manifest
   ```

   Use the revisions from that output for the three siblings. The dependency manifest also identifies the published native messaging framework and its checksum. [Dependency manifest](.github/ci/ios-dependencies.json)
2. Select Xcode 27.1 as the active developer directory. If the Metal compiler is missing, run `xcodebuild -downloadComponent MetalToolchain`.
3. From the Catbird directory, build the app with the same sibling package mode as CI:

   ```sh
   CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild \
     -project Catbird.xcodeproj -scheme Catbird \
     -destination 'generic/platform=iOS Simulator' build
   ```

   To run interactively, open `Catbird.xcodeproj`, choose the **Catbird** scheme and an installed iPhone, iPad or Mac destination, then choose **Product > Run**.

## Contributor guides

- [Contribution and testing guide](CONTRIBUTING.md)
- [Architecture, design system and repository rules](AGENTS.md)
- [Encrypted messaging in the Apple app](Catbird/Features/MLSChat/MLS_README.md)
- [Security policy](SECURITY.md)
