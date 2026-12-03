# Catbird

Native [Bluesky](https://bsky.app) and AT Protocol client for iPhone, iPad, and Mac, built with Swift 6, SwiftUI, UIKit feed virtualization, and [Petrel](https://github.com/joshlacal/Petrel).

## Catbird 1.0 Highlights

- **3-Step Feeds-First Onboarding (`#161`):** Fast topic and feed discovery powered by the community intelligence catalog with opt-in account follows, Peek previews, and Kit primitives.
- **Responsive Typography & Liquid Glass (`#163`, `#168`):** `CatbirdBrand v0.2.2` responsive `Measure` reading widths, macOS reading-body scale, Apple secondary text scale in native feed rows, Light/Dim/True Black themes, and Liquid Glass on iOS 26 and macOS Tahoe 26.
- **Post-Quantum Encrypted Chat (`CatbirdMLSCore v1.5.29`):** End-to-end encrypted 1:1 and group messaging on OpenMLS `0.10.0-rc.1` (`0x0010` `MLS_128_MLKEM768X25519_AES128GCM_SHA256_Ed25519`) alongside standard Bluesky DMs, with `< 15 MiB` Notification Service Extension decryption of `SealedWake` v2 pushes.
- **Encrypted Group Invite Links (`#169`, `#171`):** Zero-trust shareable `/join` group invite links supporting open or admin-approved admission, each with an optional allowlist, with URL-fragment secret isolation, expiration/use limits, and in-app join-request review.
- **Labyrinth E2EE Backups & Device Recovery:** Zero-knowledge message history archived in AT Protocol Spaces with 40-character recovery codes, Passkey PRF, and 6-digit `CPace + ML-KEM-768` device pairing.
- **Private Circles & Sandboxed Web Tiles:** Encrypted audience Circles (up to 150 members) on AT Protocol Spaces and isolated custom-scheme Web Tiles in feeds, quotes, and chat.
- **Multi-Account Isolation (`#164`, `#170`):** Per-account SQLCipher databases, scoped Keychain credentials, and per-account push unregistration on sign-out.

## Requirements

- iOS 18.0+ / iPadOS 18.0+ (Liquid Glass and Apple Intelligence features enabled on iOS 26+)
- macOS 26.0+ (macOS 13.0+ SDK compatibility)
- Xcode 26+ / Swift 6.0

## Building

1. Clone the repository (or open within the sibling workspace for local `CatbirdMLSCore` / `Petrel` development):
   ```bash
   git clone https://github.com/joshlacal/Catbird.git
   cd Catbird
   open Catbird.xcodeproj
   ```
2. Pinned Swift package revisions and `CatbirdMLSCore v1.5.29` binary provenance are verified in CI via `scripts/verify_ios_ci_dependencies.py`.

## Documentation

- Agent & contributor build guidelines: [AGENTS.md](AGENTS.md) and [CONTRIBUTING.md](CONTRIBUTING.md)
- Security policy: [SECURITY.md](SECURITY.md)
