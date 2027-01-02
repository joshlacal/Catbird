# Agent instructions for Catbird (`CLAUDE.md` imports this file).

## Development Principles

- **Production-ready code only**: All code must be complete, release-quality implementations. No placeholders, fallbacks, mock implementations, or "TODO" comments. Never write speculative comments like "in a real implementation".
- **Build freely**: Builds take ~20s — verify compilation with real builds (`xcodebuild` or `XcodeBuildMCP`).
- **Full verification loop**: Build → Run → Inspect UI (`snapshot_ui` / UI tree) → Screenshot → Test.
- **No timeline estimates**: Do not predict duration or completion dates in documentation.
- **No dates in documentation**: Avoid date-based references that become stale immediately.
- **Session notes**: Place temporary fix/debug notes in `docs/session-notes/` (gitignored).
- **Keep root clean**: Never clutter repository root with ad-hoc documentation or fix files.
- **Work continuously**: Execute tasks completely to done without premature stopping.

## Project Overview

Catbird is a native Bluesky and AT Protocol client for iOS, iPadOS and macOS. It uses `Petrel` and `PetrelCatbird` for AT Protocol and Catbird lexicon communication, and `CatbirdMLSCore` (the Swift wrapper for the Rust `catbird-mls` library) for end-to-end encrypted messaging, Partridge history backups, and private encrypted Circles. See the [build guide](README.md#build-the-apple-app) for the sibling package pins (`.github/ci/ios-dependencies.json`) and Xcode version used by CI.

### Platform Support & Targets
- **iPhone and iPad (`iOS 18+`)**: Uses direct UIKit navigation and collection-backed view controllers across primary scrolling and chat surfaces (Waves 3–4 UIKit shell cutover: `FeedCollectionViewControllerIntegrated`, `HomeFeed` / `FeedScreen` view controllers, `ThreadViewController`, `ProfileViewController`, `SearchViewController`, `ChatListHostViewController`, `DirectChatDraftViewController`, Bluesky and MLS chat controllers using native `keyboardLayoutGuide`, and `AgeProtectedContainerViewController` forwarding `navigationItem` and `contentScrollView`), adopting Liquid Glass on iOS 26 and later.
- **Mac (`macOS 15.6+`)**: Uses a SwiftUI timeline (`FeedPostRow`) and adopts Liquid Glass on macOS 26 and later.
- **Extensions & Local Packages**: `CatbirdNotificationWidget`, `CatbirdFeedWidget`, `NotificationServiceExtension`, and `SharedDraftImporter` share state via App Groups (`group.blue.catbird.shared`) and Keychain access groups; local Swift packages live under `Packages/CatbirdDependencies`, `Packages/CatbirdShared`, `Packages/CatbirdMacros`, `Packages/CatbirdStoryCanvas` (Metal drawing engine for stories), and `tools/design-lint`.
- **Build Phase Sandboxing**: Every Xcode target enforces `ENABLE_USER_SCRIPT_SANDBOXING = YES`. Any Run Script build phase must declare explicit input and output file lists.

## Build & Test

```bash
# Verify pinned sibling revisions (Petrel, PetrelCatbird, CatbirdMLSCore) and the public v1.5.48 binary
python3 scripts/verify_ios_ci_dependencies.py manifest

# Build for iOS simulator (matches CI local-integration sibling mode)
CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild -project Catbird.xcodeproj -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Run tests
CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild test -project Catbird.xcodeproj -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# Single test
CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild test -project Catbird.xcodeproj -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:CatbirdTests/<Suite>/<TestName>

# Quick syntax check
swift -frontend -parse <file.swift>

# Full typecheck with iOS SDK
swiftc -typecheck -sdk $(xcrun --show-sdk-path --sdk iphonesimulator) \
  -target arm64-apple-ios18.0 <file.swift>

# Full typecheck with macOS SDK
swiftc -typecheck -sdk $(xcrun --show-sdk-path --sdk macosx) \
  -target arm64-apple-macos15.6 <file.swift>

# Install local git hooks once (runs diff-scoped check_swift_format.sh, design_lint.sh --file, swiftlint, and check_swiftlint_baseline_hook.sh in parallel)
lefthook install

# Manual pre-review hook checks (required for jj users since jj does not trigger git hooks automatically)
lefthook run pre-commit
lefthook run pre-push

# Format check & auto-format using Apple's built-in swift format (.swift-format, 2-space indentation)
xcrun swift format lint --strict --configuration .swift-format <file.swift>
xcrun swift format --in-place --configuration .swift-format <file.swift>

# Lint (strict design-system gate: SwiftLint design rules + SwiftSyntax AST + monotonic budget ratchet)
./scripts/design_lint.sh

# Fast design lint on changed files only (vs main; also run on pre-push via lefthook)
./scripts/design_lint.sh --diff

# Single-file design lint (used by editor/agent/pre-commit hooks)
./scripts/design_lint.sh --file Catbird/Features/<Path>/<File>.swift

# Lock in reduced design-lint counts after cleaning up an existing file (never raise ceilings without approval)
./scripts/design_lint.sh --write-budget

# Visual QA screen wall (Tier-2 CatbirdDesignCatalogUITests + CatbirdDesignInspector + accessibility audit)
../scripts/visual-qa/screen-wall.sh

# Enforced general SwiftLint (all Swift targets against per-file, per-rule count budget; zero-growth ratchet in CI)
swiftlint lint --reporter json --quiet | python3 scripts/check_swiftlint_baseline.py --check --budget .swiftlint-budget.json --report -
./scripts/check_swiftlint_baseline_hook.sh --base-ref origin/main

# Supply-chain, entitlement, and workflow guardrails (Linux/macOS CI parity)
python3 scripts/check_branch_pins.py
python3 scripts/generate_open_source_licenses.py --check-metadata
python3 scripts/check_workflow_guardrails.py
./scripts/audit_entitlements.sh
```

Before merging, commit and run the pull request checks that need a Mac here instead of waiting for hosted runners. The script needs Periphery 3.8.0 and a simulator that nothing else is using:

```bash
SIM_UDID=<your simulator> ./scripts/ci/local_checks.sh        # or only: lint, dead, test
```

### CI Guardrails (`.github/workflows/`)
- **Design & Swift Hygiene**: `swift-lint-format.yml` (consolidated single-runner check gated by `run-ci` on PRs and running on `merge_group`/`main`/`staging`: `swift format lint --strict` + `.swiftlint-budget.json` zero-growth check + `tools/design-lint` SwiftSyntax tests + `./scripts/design_lint.sh --check-ratchet` + `DESIGN_DEBT_APPROVED` PR gate) and `periphery-dead-code.yml` (automatic lightweight Ubuntu `--diff-budgets` gate on PRs changing `.periphery*`, full single-arch `arm64` scan on `main`/`staging`/`merge_group`/weekly).
- **Platform & Visual Suites**: `ios-keychain-tests.yml` (gated by `run-ci` on PRs and running on `merge_group`/`main`/`staging`: signed simulator keychain, MLS FFI, and Circle suites across 3 unit shards + PR UI smoke tests), `macos-build.yml` (`MacOSTests` test plan), `catbird-macros-tests.yml`, `ios-visual-qa.yml` (`../scripts/visual-qa/screen-wall.sh`), and `entitlement-audit.yml` (`audit_entitlements.sh`).
- **Linux Supply-Chain & Secret Checks**: `dependency-guardrails.yml` (rejects unallowlisted mutable branch pins via `check_branch_pins.py` and validates `OpenSourceLicenseCatalog.swift` against `Package.resolved`), `dependency-security.yml` (`osv-scanner` SARIF scan across `Package.resolved` lockfiles), `secret-scan.yml` (`gitleaks` commit scan), `workflow-lint.yml` (`actionlint` + 40-char Action SHA pin and permission checks), and `sibling-drift-check.yml`.

## Design System Contract (Mandatory for All UI Work)

Every SwiftUI, UIKit, and Widget change MUST adhere to Catbird's design system (`Catbird/Core/UI/Kit/`) and pass `./scripts/design_lint.sh` (enforced in CI via `.github/workflows/swift-lint-format.yml`):

- **Tokens (`Core/UI/Kit/CatbirdTokens.swift`)**:
  - **Spacing**: Strict 4pt grid via `Space.*` (`hairline` 2, `xs` 4, `sm` 8, `md` 12, `lg` 16, `xl` 20, `xxl` 24, `x3l` 32, `x4l` 40, `x5l` 48, `x6l` 64, `screenMargin` 16). Never write raw numeric `.padding(N)`, `VStack/HStack(spacing: N)`, `EdgeInsets`, or off-4pt-grid literals.
  - **Radii**: Always continuous squircles via `Radius.*` (4 / 8 / 12 / 16 / 24) with `.catbirdClip(.x)` or `Radius.x.shape`. Never use `.cornerRadius(...)`, `.clipShape(.rect(cornerRadius:))`, raw `RoundedRectangle(cornerRadius:)`, or raw UIKit `.layer.cornerRadius = N`.
  - **Sizes & Motion**: Use `ControlHeight` (32/40/48, `minHitTarget` 44), `AvatarSize` (24/32/40/48/64/96), `Elevation`, and `Motion.*` / `.catbirdAnimation(...)` / `Motion.withAnimation(...)` (Reduce Motion aware). Never use raw `.animation(...)`, `withAnimation(.spring/...)`, or `UIView.animate` without Reduce Motion.
  - **Legacy banned**: Never introduce new `DesignTokens.*`, `.spacingSM/Base/...`, `.cornerRadiusMD()`, `.designBody()`, or `.buttonStyle(.bordered/.borderedProminent)`.
- **Kit Components & 3D Mascot (`Core/UI/Kit/`)**: Reuse `CatbirdButtonStyle` (`.buttonStyle(.catbird(...))`), `CatbirdIconButton`, `FollowButton`, `FeedLibraryButton`, `.catbirdCard(.embed/.panel/.notice(...))`, `CatbirdChip`, `CatbirdBadge`, `CatbirdNotice`, `CompactPostCard`, `CatbirdTextField`, `CatbirdAvatar`, `CatbirdSectionHeader`, `CatbirdHairline`, `CatbirdSheetChrome`, `BirdSpinner`, `CatbirdEmptyState`, and `ErrorStateView` instead of hand-rolling duplicates. The 3D RealityKit Gray Catbird mascot (`BirdSpinner`, `BirdRig`, `SignInPerch`, `Resources/Models/Catbird.usdz`, `Resources/Models/Perch.usdz`) and selectable 3D app icon variants are produced via `tools/bird-art/`. Likes, reposts, follows, publishing, chat send/receive, pull-to-refresh arming/landing, and poking the bird go through `CatbirdFeedback.play(...)` (paired haptic + toggleable bird-voice sound), never a raw `PlatformHaptics` call or unapproved sound file. Push notification sounds are the `bird-notify-*.wav` files named in `Core/Settings/PushNotificationSound.swift` (kept in sync with Nest's APNs payload names).
- **Control Density & Toolbar Rules**:
  - Never place more than 4 buttons or icons in a single horizontal row.
  - Cap the inline post action bar at 4 actions (`Reply`, `Repost`, `Like`, `Share`); keep `Bookmark`, `Ask Catbird`, and moderation actions in the `...` overflow menu without duplicate toolbar buttons.
  - Keep the top-trailing avatar menu strictly to `View Profile`, `Quick Filters` (feed screens only), `Accounts`, and `Settings`, and avoid duplicating controls that already live in leading navigation or `...` menus.
- **Typography**: Use `.appFont(AppTextRole.*)` in SwiftUI and `AppUIFont.font(...)` in UIKit so user font family, scale, line spacing, and Dynamic Type apply everywhere. Never use `.font(.system(...))`, `.font(.body/.headline/...)`, standalone `.fontWeight`/`.bold()` without `.appFont`, or raw `UIFont.systemFont`. Also break up deeply nested SwiftUI header/toolbar expressions into small subviews so Release builds do not hit Swift type-checker timeouts.
- **Theme, Color & Liquid Glass**: Use `CatbirdTheme` (`@Environment(\.catbirdTheme)`) / `ThemeColors` semantic surfaces, text, borders, and accents (`accentChrome`, `accentText`, `onAccent`) across Light, Dim, and True Black modes. Never hardcode `Color.blue`/`.blue`/`UIColor.systemBlue`, raw `Color.white`/`Color.black`/`Color(red:/hex:)`, or magic `.opacity(...)`. Use `.catbirdGlass(...)` for glass surfaces (never legacy `.ultraThinMaterial`/`.regularMaterial`/`UIBlurEffect`).
- **Accessibility**: Every interactive control MUST preserve a ≥44×44pt hit target (`ControlHeight.minHitTarget`), grow cleanly under Dynamic Type AX3, and honor Reduce Transparency & Reduce Motion.
- **Ratchet Policy**: `.design-lint-budget.json` is strictly monotonic. New files must have **0** violations. If your changes reduce violations in an existing file, run `./scripts/design_lint.sh --write-budget` to lock in the improvement. Any budget ceiling increase requires explicit `DESIGN_DEBT_APPROVED` PR approval + a `docs/DECISIONS.md` entry, and any inline suppression (`// design-lint:ignore <rule> -- reason: <why> (<#issue|DECISIONS.md>)`) must include a reason and reference.

### Testing
- **Frameworks**: Swift Testing (`@Test`) preferred for all new tests; XCTest for legacy suites.
- **Unit tests**: `CatbirdTests/` mirroring module paths; test plans under `TestPlans/`.
- **UI & Visual QA tests**: `CatbirdUITests/` and `../scripts/visual-qa/screen-wall.sh`.
- **Tooling**: Prefer `XcodeBuildMCP` for builds/tests and `snapshot_ui` / elementRef actions for simulator automation.

## Project Structure

```
Catbird/
├── App/                    # App entry point, scene window host & UI fixtures
├── AppIntents/             # Siri, Shortcuts & Spotlight intents (Petrel-generated + messaging)
├── Core/                   # Core infrastructure
│   ├── Extensions/         # Cross-platform Swift extensions
│   ├── Models/             # Shared data models
│   ├── Moderation/         # Moderation policy, automated-funnel rules & CatbirdSpamLabelHydrator
│   ├── Navigation/         # AppNavigationManager, CatbirdRoute & scene coordinators
│   ├── Networking/         # URL handling, hardened fetchers & network utilities
│   ├── Onboarding/         # Welcome onboarding, starter packs & NUX presenters
│   ├── Services/           # Keychain, caches, account purgers, Ask Catbird & diagnostics
│   ├── Settings/           # Feature flags, MLS preference keys & notification sounds
│   ├── State/              # AppState, AppStateManager, AuthManager, PostShadowManager, GraphManager
│   ├── UI/                 # Catbird Design System (Core/UI/Kit/), 3D mascot & Liquid Glass helpers
│   └── Utilities/          # Helper utilities & platform abstractions
├── Features/               # Feature modules
│   ├── Auth/               # Authentication, SignInPerch & account switcher
│   ├── Chat/               # Bluesky DMs, ChatTabView & UIKit chat list/draft controllers
│   ├── Feed/               # Timelines, FeedTuner, FeedModel, UIKit collection controllers & prefetching
│   ├── Media/              # Image & video handling (ImageLoadingManager, VideoAssetManager)
│   ├── MLSChat/            # End-to-end encrypted MLS conversations, devices & Partridge backups
│   ├── UnifiedChat/        # Shared transcript rendering and conversation data sources
│   ├── Moderation/         # Content moderation, reporting & filtering UI
│   ├── Notifications/      # Push notifications, spam/bot shielding & notification list
│   ├── Profile/            # User profiles & actor details (UIKit ProfileViewController on iOS)
│   ├── RepositoryBrowser/  # CAR file parsing and browsing (experimental)
│   ├── Search/             # Search & discover (UIKit SearchViewController on iOS)
│   ├── Settings/           # App settings & preferences
│   └── Stories/            # Story editor on top of Packages/CatbirdStoryCanvas (no posting yet)
└── Resources/              # Assets, 3D USDZ models (Catbird.usdz, Perch.usdz), and string catalogs
```

## Architecture & Key Patterns

### State Management
```
AppStateManager (per-account lifecycle & switching)
└── AppState (@Observable, per authenticated account)
    ├── AuthManager (OAuth / gateway sessions & Keychain credentials)
    ├── PostShadowManager (Actor — thread-safe optimistic post interactions)
    ├── PreferencesManager (user preferences with server sync)
    ├── GraphManager (social graph cache)
    └── NotificationManager (push registration, unread state & spam shielding)
```

### Key Patterns
- **MVVM with `@Observable`**: Use the `@Observable` macro for ViewModels and state objects (NOT `ObservableObject` or Combine).
- **Actors for thread-safe state**: Use `actor` for shared mutable state like `PostShadowManager` (optimistic likes, reposts, replies).
- **Structured concurrency**: `async`/`await` throughout; adhere to Swift 6 strict concurrency.
- **Navigation & Native iOS Chrome**: Central `AppNavigationManager` coordinates type-safe routes (`CatbirdRoute` / `NavigationDestination`), pushing direct UIKit controllers on iOS with native `keyboardLayoutGuide` and scroll-edge integration rather than wrapping scrollable screens in nested hosting band-aids.
- **FeedTuner & Cycle Guards**: Intelligent thread consolidation, deduplication, and self-URI cycle protection across timelines and thread views.

### Feed Implementation
- **iOS**: `UICollectionView` via `FeedCollectionViewControllerIntegrated` pushed directly onto UIKit navigation (`HomeFeed` / `FeedScreen` view controllers, native FAB zoom, `UIUpdateLink` on iOS 18+).
- **macOS**: SwiftUI `List` with `FeedPostRow` components (native macOS scrolling).
- Both platforms share the underlying `FeedModel`, `FeedManager`, and `FeedPrefetchingManager`.

## Code Style

- **Indentation**: 2 spaces (not tabs), enforced by `.swift-format`.
- **Swift 6 Strict Concurrency**: All code must compile cleanly under Swift 6 strict concurrency checks.
- **State**: `@Observable` macro for observable state (avoid `ObservableObject` unless required by external APIs).
- **Actors**: Use actors for shared mutable state.
- **Async/Await**: Native Swift concurrency for all async operations.
- **Closure capture**: Explicit `self` capture semantics required by Swift 6.
- **Logging**: `OSLog` with subsystem `"blue.catbird"` or `"Catbird"` and specific categories. Never log sensitive credentials, invite secrets, or tokens.
- **Sectioning**: Use `// MARK: - <Section>` to organize files.

## Cross-Platform Development

### Conditional Compilation
Use ViewModifier protocols or helper properties, **NEVER** inline `#if` inside modifier chains:

```swift
// CORRECT — ViewModifier abstraction
var body: some View {
  VStack {
    // content
  }
  .modifier(PlatformSpecificModifier())
}

private struct PlatformSpecificModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarHidden(true)
    #elseif os(macOS)
    content.frame(minWidth: 480)
    #endif
  }
}

// WRONG — conditional in modifier chain
#if os(iOS)
.navigationBarHidden(true)
#elseif os(macOS)
.frame(minWidth: 480)
#endif
```

### Platform-Specific Values
Compute platform-specific values in helper functions or computed properties:

```swift
private func bottomPadding(for geometry: GeometryProxy) -> CGFloat {
  #if os(iOS)
  max(geometry.safeAreaInsets.bottom, 24)
  #else
  24
  #endif
}
```

### Availability Annotations
Always include both platforms in `@available`:
```swift
@available(iOS 26.0, macOS 26.0, *)
```

### Platform Utilities (`Core/Extensions/`)
- `CrossPlatformImage.swift`: Unified cross-platform image representation (`UIImage` / `NSImage`).
- `PlatformColors.swift`: Semantic platform color definitions.
- `PlatformDeviceInfo.swift`: Idiom, model, and device capability detection.
- `PlatformHaptics.swift`: Haptic feedback abstraction (no-op on macOS).
- `PlatformScreenInfo.swift`: Screen metrics, scale, and safe area helpers.
- `PlatformSystem.swift`: System integration utilities.

## Liquid Glass (iOS 26 & macOS Tahoe 26)

Liquid Glass is the standard translucent material design system for controls, navigation, and overlays.

### Key APIs
- `.catbirdGlass(...)` / `.glassEffect()`: Apply regular, clear, or interactive glass surfaces via Catbird's design-system wrappers.
- `GlassEffectContainer`: Group multiple glass views for batch rendering and optimal performance.
- `.glassEffectUnion(id:namespace:)`: Merge adjacent glass views into a unified fluid glass shape.
- `.glassEffectID(_:in:)`: Morphing transitions between glass elements across state changes.
- **Automatic adoption**: Standard navigation bars, tab bars, sidebars, sheets, and controls adopt Liquid Glass automatically.
- **Custom backgrounds**: Never use legacy `Material.ultraThinMaterial` / `Material.regularMaterial` / `UIBlurEffect` backgrounds.
- **Accessibility**: Always verify layouts with "Reduce Transparency" and "Reduce Motion" enabled.

## Key Components & Subsystems

- **AuthManager & Gateway OAuth**: Confidential-client OAuth via Nest (`api.catbird.blue`), incremental permission upgrades (`GatewayPermission`), DPoP key management, and multi-account isolation via `AppStateManager`.
- **Encrypted MLS Chat & Partridge Backups (`CatbirdMLSCore`)**:
  - Uses Rust `catbird-mls` via UniFFI with OpenMLS `0.10.0-rc.1` hybrid post-quantum suite `0x0010` (`MLKEM768X25519`) and per-account SQLCipher databases.
  - On by default per account, with its permissions requested at sign-in. Device keys, enrollment and MLS traffic wait until the user continues past the one-time introduction (`ExperimentalSettings.isMLSRuntimeAllowed`); before that the app only makes read-only Spaces capability checks. Settings > Messages > Encrypted Chat turns it off.
  - Strict channel isolation: Catbird never silently falls back or routes messages between encrypted MLS conversations and plain Bluesky DMs.
  - Non-destructive sign-out: signing out retains per-account encrypted SQLCipher chat databases on device (`AccountLocalDataPurger` / sign-out preflight preserves encrypted chat state across re-login) while unregistering push delivery for the signed-out account.
  - Partridge history backups (`blue.catbird.partridge.*`, formerly Labyrinth) archive encrypted history to AT Protocol Spaces and support post-OAuth hybrid-PQ QR device pairing plus recovery-code / passkey restore.
  - Background push enrichment (`NotificationServiceExtension`) checks `os_proc_available_memory()` headroom before running `CatbirdMLSCore.MLSPushExtensionProcessor` so low-memory wakes degrade cleanly to generic content without extension termination.
- **Encrypted Circles (`blue.catbird.circle`)**: Audience-restricted encrypted social feeds gated per account by `AppState.circleCapability` (`com.atproto.space.listSpaces?type=blue.catbird.circle&limit=1` read probe + Circle AppView status once `.circleSpaces` is granted, at sign-in or later; see `docs/circles-capability-gating.md`). Private Circle drafts never silently downgrade to public posts if capability becomes unavailable.
- **Anti-Spam & Moderation (`Core/Moderation/`)**: `CatbirdSpamLabelHydrator` and `AutomatedFunnelLabelPolicy` hydrate and display Catbird anti-spam labels across profiles, notifications, and threads, while frame-0 notification shielding filters automated-funnel and spam-labeled activity before display.
- **FeedModel, FeedManager & PostShadowManager**: Observable timeline pagination, cursor tracking, `FeedTuner` consolidation, `ImageLoadingManager` / `VideoAssetManager` media pipelines, and actor-isolated optimistic post mutations.
- **AT Protocol (`Petrel` & `PetrelCatbird`)**: Generated lexicon models and `ATProtoClient` async/await networking. Never hand-edit generated SDK sources.
- **Experimental Features**: CAR file repository browser and account data tools managed under Settings > Advanced > Experimental Features.

## Debugging

- **Network logging**: `ATProtoClient` logs requests and responses via `OSLog` (redacting credentials and invite fragments).
- **Console filtering**: Filter Console.app / log streams by subsystem `"blue.catbird"` or `"Catbird"` and category.
- **Diagnostics bundles**: Support diagnostic exports route through `DiagnosticsBundleBuilder` and `SensitiveTempFileStore` with automatic secret redaction.
- **Performance profiling**: Use Xcode Instruments (Time Profiler, Allocations) to check for retain cycles (`[weak self]`), main-thread hitches during UIKit cell sizing, and SwiftUI view body re-evaluation.
