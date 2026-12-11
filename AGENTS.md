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

Catbird is a SwiftUI Bluesky client for iOS, iPadOS and macOS. It uses Petrel for AT Protocol communication and CatbirdMLSCore for encrypted messaging. See the [build guide](README.md#build-the-apple-app) for the sibling packages and Xcode version used by CI.

### Platform Support
- The iPhone and iPad app targets iOS 18 and later. It uses UIKit for feed scrolling and adopts Liquid Glass on iOS 26 and later.
- The Mac app targets macOS 15.6 and later. It uses a SwiftUI feed and adopts Liquid Glass on macOS 26 and later.
- **Widgets**: `CatbirdNotificationWidget` and `CatbirdFeedWidget` (shares data via App Groups).

## Build & Test

```bash
# Build for iOS simulator
xcodebuild -project Catbird.xcodeproj -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Run tests
xcodebuild test -project Catbird.xcodeproj -scheme Catbird \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# Single test
xcodebuild test -project Catbird.xcodeproj -scheme Catbird \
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

# Install local git hooks once (runs swift format lint, design_lint.sh --file, and swiftlint in parallel)
lefthook install

# Manual pre-review hook check (required for jj users since jj does not trigger git hooks automatically)
lefthook run pre-commit

# Format check & auto-format using Apple's built-in swift format (.swift-format, 2-space indentation)
xcrun swift format lint --strict --configuration .swift-format <file.swift>
xcrun swift format --in-place --configuration .swift-format <file.swift>

# Lint (strict design-system gate: SwiftLint design rules + SwiftSyntax AST + monotonic budget ratchet)
./scripts/design_lint.sh

# Fast design lint on changed files only (vs main; also run on pre-push via lefthook)
./scripts/design_lint.sh --diff

# Single-file design lint (used by editor/agent/pre-commit hooks)
./scripts/design_lint.sh --file Catbird/Features/<Path>/<File>.swift

# Enforced general SwiftLint (all 7 Swift targets against grandfathered baseline; gated in CI)
swiftlint lint --strict --baseline .swiftlint-baseline.json
```

## Design System Contract (Mandatory for All UI Work)

Every SwiftUI, UIKit, and Widget change MUST adhere to Catbird's design system (`Catbird/Core/UI/Kit/`) and pass `./scripts/design_lint.sh` (enforced in CI via `.github/workflows/design-lint.yml`):

- **Tokens (`Core/UI/Kit/CatbirdTokens.swift`)**:
  - **Spacing**: Strict 4pt grid via `Space.*` (`hairline` 2, `xs` 4, `sm` 8, `md` 12, `lg` 16, `xl` 20, `xxl` 24, `x3l` 32, `x4l` 40, `x5l` 48, `x6l` 64, `screenMargin` 16). Never write raw numeric `.padding(N)`, `VStack/HStack(spacing: N)`, `EdgeInsets`, or off-4pt-grid literals.
  - **Radii**: Always continuous squircles via `Radius.*` (4 / 8 / 12 / 16 / 24) with `.catbirdClip(.x)` or `Radius.x.shape`. Never use `.cornerRadius(...)`, `.clipShape(.rect(cornerRadius:))`, raw `RoundedRectangle(cornerRadius:)`, or raw UIKit `.layer.cornerRadius = N`.
  - **Sizes & Motion**: Use `ControlHeight` (32/40/48, `minHitTarget` 44), `AvatarSize` (24/32/40/48/64/96), `Elevation`, and `Motion.*` / `.catbirdAnimation(...)` / `Motion.withAnimation(...)` (Reduce Motion aware). Never use raw `.animation(...)`, `withAnimation(.spring/...)`, or `UIView.animate` without Reduce Motion.
  - **Legacy banned**: Never introduce new `DesignTokens.*`, `.spacingSM/Base/...`, `.cornerRadiusMD()`, `.designBody()`, or `.buttonStyle(.bordered/.borderedProminent)`.
- **Kit Components (`Core/UI/Kit/`)**: Reuse `CatbirdButtonStyle` (`.buttonStyle(.catbird(...))`), `CatbirdIconButton`, `FollowButton`, `FeedLibraryButton`, `.catbirdCard(.embed/.panel/.notice(...))`, `CatbirdChip`, `CatbirdBadge`, `CatbirdNotice`, `CompactPostCard`, `CatbirdTextField`, `CatbirdAvatar`, `CatbirdSectionHeader`, `CatbirdHairline`, `CatbirdSheetChrome`, `BirdSpinner`, `CatbirdEmptyState`, and `ErrorStateView` instead of hand-rolling duplicates. Likes, reposts, follows, publishing, chat send/receive, a pull to refresh (the pull arming, and new posts landing) and poking the bird go through `CatbirdFeedback.play(...)` (paired haptic + bird-voice sound; rules in the workspace `docs/brand/10-delight.md`), never a hand-picked `PlatformHaptics` call or a new sound file. Push notification sounds are the `bird-notify-*.wav` files named in `Core/Settings/PushNotificationSound.swift`; the gateway sends the same names (nest `catbird/src/services/push/apns.rs`), so rename or add one in both places.
- **Typography**: Use `.appFont(AppTextRole.*)` in SwiftUI and `AppUIFont.font(...)` in UIKit so user font family, scale, line spacing, and Dynamic Type apply everywhere. Never use `.font(.system(...))`, `.font(.body/.headline/...)`, standalone `.fontWeight`/`.bold()` without `.appFont`, or raw `UIFont.systemFont`.
- **Theme, Color & Liquid Glass**: Use `CatbirdTheme` (`@Environment(\.catbirdTheme)`) / `ThemeColors` semantic surfaces, text, borders, and accents (`accentChrome`, `accentText`, `onAccent`) across Light, Dim, and True Black modes. Never hardcode `Color.blue`/`.blue`/`UIColor.systemBlue`, raw `Color.white`/`Color.black`/`Color(red:/hex:)`, or magic `.opacity(...)`. Use `.catbirdGlass(...)` for glass surfaces (never legacy `.ultraThinMaterial`/`.regularMaterial`/`UIBlurEffect`).
- **Accessibility**: Every interactive control MUST preserve a ≥44×44pt hit target (`ControlHeight.minHitTarget`), grow cleanly under Dynamic Type AX3, and honor Reduce Transparency & Reduce Motion.
- **Ratchet Policy**: `.design-lint-budget.json` is strictly monotonic. New files must have **0** violations. If your changes reduce violations in an existing file, run `./scripts/design_lint.sh --write-budget` to lock in the improvement. Any budget ceiling increase requires explicit `DESIGN_DEBT_APPROVED` PR approval + a `docs/DECISIONS.md` entry, and any inline suppression (`// design-lint:ignore <rule> -- reason: <why> (<#issue|DECISIONS.md>)`) must include a reason and reference.

### Testing
- **Frameworks**: Swift Testing (`@Test`) preferred for all new tests; XCTest for legacy suites.
- **Unit tests**: `CatbirdTests/` mirroring module paths.
- **UI tests**: `CatbirdUITests/`.
- **Tooling**: Prefer `XcodeBuildMCP` for builds/tests and `snapshot_ui` / elementRef actions for simulator automation.

## Project Structure

```
Catbird/
├── App/                    # App entry point & lifecycle
├── Core/                   # Core infrastructure
│   ├── Extensions/         # Cross-platform Swift extensions
│   ├── Models/             # Shared data models
│   ├── Navigation/         # AppNavigationManager & navigation handlers
│   ├── Networking/         # URL handling & network utilities
│   ├── Services/           # Core services (KeychainManager, caches, purgers)
│   ├── State/              # AppState, AuthManager, PostShadowManager, GraphManager
│   ├── UI/                 # Reusable UI components & Liquid Glass helpers
│   └── Utilities/          # Helper utilities & platform abstractions
├── Features/               # Feature modules
│   ├── Auth/               # Authentication & account switcher
│   ├── Chat/               # MLS encrypted direct messaging
│   ├── Feed/               # Timelines, FeedTuner, FeedModel, prefetching
│   ├── Media/              # Image & video handling (ImageLoadingManager, VideoAssetManager)
│   ├── MLSChat/            # Encrypted conversation, device and backup screens
│   ├── UnifiedChat/        # Shared message rendering and data sources
│   ├── Moderation/         # Content moderation & filtering
│   ├── Notifications/      # Push notifications & notification list
│   ├── Profile/            # User profiles & actor details
│   ├── RepositoryBrowser/  # CAR file parsing and browsing (experimental)
│   ├── Search/             # Search functionality & discover
│   └── Settings/           # App settings & preferences
└── Resources/              # Assets, localization, and preview data
```

## Architecture & Key Patterns

### State Management
```
AppState (@Observable)
├── AuthManager (authentication & credentials)
├── PostShadowManager (Actor — thread-safe post interactions)
├── PreferencesManager (user preferences with server sync)
├── GraphManager (social graph cache)
└── NotificationManager (push notifications)
```

### Key Patterns
- **MVVM with `@Observable`**: Use the `@Observable` macro for ViewModels and state objects (NOT `ObservableObject` or Combine).
- **Actors for thread-safe state**: Use `actor` for shared mutable state like `PostShadowManager` (optimistic likes, reposts, replies).
- **Structured concurrency**: `async`/`await` throughout; adhere to Swift 6 strict concurrency.
- **NavigationHandler protocol**: Central `AppNavigationManager` coordinates type-safe destinations (`NavigationDestination`).
- **FeedTuner**: Intelligent thread consolidation and deduplication for timelines.

### Feed Implementation
- **iOS**: `UICollectionView` via `FeedCollectionViewControllerIntegrated` (touch-optimized, fast scrolling, UIUpdateLink on iOS 18+).
- **macOS**: SwiftUI `List` with `FeedPostRow` components (native macOS scrolling).
- Both platforms share the underlying `FeedModel`, `FeedManager`, and `FeedPrefetchingManager`.

## Code Style

- **Indentation**: 2 spaces (not tabs).
- **Swift 6 Strict Concurrency**: All code must compile cleanly under Swift 6 strict concurrency checks.
- **State**: `@Observable` macro for observable state (avoid `ObservableObject` unless required by external APIs).
- **Actors**: Use actors for shared mutable state.
- **Async/Await**: Native Swift concurrency for all async operations.
- **Closure capture**: Explicit `self` capture semantics required by Swift 6.
- **Logging**: `OSLog` with subsystem `"blue.catbird"` or `"Catbird"` and specific categories. Never log sensitive credentials or tokens.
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
- `.glassEffect()`: Apply regular, clear, or interactive glass to any view (`.glassEffect(.regular.interactive())`).
- `GlassEffectContainer`: Group multiple glass views for batch rendering and optimal performance.
- `.glassEffectUnion(id:namespace:)`: Merge adjacent glass views into a unified fluid glass shape.
- `.glassEffectID(_:in:)`: Morphing transitions between glass elements across state changes.
- **Automatic adoption**: Standard SwiftUI navigation bars, tab bars, sidebars, sheets, and controls adopt Liquid Glass automatically.
- **Custom backgrounds**: Remove legacy `Material.ultraThinMaterial` / `Material.regularMaterial` backgrounds in favor of automatic adoption or `.glassEffect()`.
- **Accessibility**: Always verify layouts with "Reduce Transparency" and "Reduce Motion" enabled.

## Key Components & Subsystems

- **AuthManager & KeychainManager**: Keychain credentials, OAuth PKCE + legacy authentication, DPoP key management, automatic token refresh.
- **FeedModel & FeedManager**: Observable timeline pagination, cursor tracking, `FeedTuner` thread consolidation, and `FeedPrefetchingManager`.
- **PostShadowManager** (Actor): Thread-safe optimistic post state (likes, reposts, thread replies) synced with server.
- **Media Managers**: `ImageLoadingManager` for pipeline prefetching and caching; `VideoAssetManager` for video playback caching.
- **AppNavigationManager**: Central coordinator for stack, tab, and split-view navigation.
- **AT Protocol**: Models generated in `Petrel/Sources/Petrel/Generated/`. All network requests use `ATProtoClient` via async/await.
- **Experimental Features**: CAR file repository browser and account data migration tools managed by `ExperimentalFeaturesCoordinator` (Settings > Advanced > Experimental Features).

## Debugging

- **Network logging**: `ATProtoClient` logs all requests and responses via OSLog.
- **Console filtering**: Filter Console.app / log streams by subsystem `"Catbird"` or category.
- **Performance profiling**: Use Xcode Instruments (Time Profiler, Allocations) to check for retain cycles (`[weak self]`), excessive SwiftUI redraws, and view body evaluation overhead.
