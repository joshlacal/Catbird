//
//  CatbirdAvatar.swift
//  Catbird
//
//  Unified avatar primitive aligned with docs/brand/08-components/avatar.md.
//  Supports circular and continuous-squircle shapes, AvatarSize tokens, moderation
//  concealment before any network fetch, synchronous Nuke memory-cache hits, a plain
//  disc while a photo loads, and deterministic initial-on-accent fallbacks.
//

import Nuke
import NukeUI
import Petrel
import SwiftUI

/// Visual clipping shape for `CatbirdAvatar`.
enum CatbirdAvatarShape: Equatable, Sendable {
  /// Standard circular user avatar (post rows, messages, comments, notifications).
  case circle
  /// Continuous squircle avatar (profile cards, group headers, featured surfaces).
  case squircle(Radius = .md)
}

struct CatbirdAvatar: View {
  let url: URL?
  let displayName: String?
  let handle: String?
  let size: CGFloat
  let shape: CatbirdAvatarShape
  let did: String?
  let labels: [ComAtprotoLabelDefs.Label]?

  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.displayScale) private var displayScale

  init(
    url: URL?,
    displayName: String? = nil,
    handle: String? = nil,
    size: CGFloat = AvatarSize.md,
    shape: CatbirdAvatarShape = .circle,
    did: String? = nil,
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) {
    self.url = url
    self.displayName = displayName
    self.handle = handle
    self.size = size
    self.shape = shape
    self.did = did
    self.labels = labels
  }

  // MARK: - Source Resolution

  enum Source {
    /// Moderation policy conceals this avatar: neutral placeholder, zero requests.
    case concealed
    /// Load (or synchronously paint from cache) this resized Nuke request.
    case image(ImageRequest)
    /// No URL supplied: render deterministic initial or person fallback.
    case placeholder
  }

  static func source(
    url: URL?,
    sizeInPoints: CGFloat,
    displayScale: CGFloat,
    did: String?,
    labels: [ComAtprotoLabelDefs.Label]?,
    policy: ModerationPolicy
  ) -> Source {
    if policy.concealsAvatar(did: did, labels: labels) {
      return .concealed
    }
    guard let request = resizedRequest(for: url, sizeInPoints: sizeInPoints, displayScale: displayScale) else {
      return .placeholder
    }
    return .image(request)
  }

  nonisolated static func resizedRequest(for url: URL?, sizeInPoints: CGFloat, displayScale: CGFloat) -> ImageRequest? {
    guard let url else { return nil }
    let effectiveScale = displayScale > 0 ? displayScale : 1.0
    let pixelDimension = max(1, (sizeInPoints * effectiveScale).rounded(.toNearestOrAwayFromZero))
    let processors = ImageRequestFactory.squareProcessors(pixelDimension: pixelDimension, contentMode: .aspectFill)
    return ImageRequest(url: url, processors: processors, priority: .high)
  }

  // MARK: - Deterministic Fallback

  /// First letter or number of `displayName`, else of `handle`; a name made only of symbols
  /// gives its first visible one. Nil when anonymous.
  static func fallbackInitial(displayName: String?, handle: String?) -> String? {
    for case let name? in [displayName, handle] {
      let initial = name.first { $0.isLetter || $0.isNumber } ?? name.first(where: isVisible)
      if let initial { return String(initial).uppercased() }
    }
    return nil
  }

  /// Names can start with invisible direction marks, which would leave the disc blank.
  private static func isVisible(_ character: Character) -> Bool {
    !character.isWhitespace
      && character.unicodeScalars.contains { !$0.properties.isDefaultIgnorableCodePoint }
  }

  /// What the fallback color is tied to. The DID comes first because names and handles change.
  static func fallbackSeed(did: String?, displayName: String?, handle: String?) -> String? {
    did ?? handle ?? displayName
  }

  /// Deterministic accent option keyed by stable user identity so missing avatars stay recognizable.
  static func fallbackPalette(seed: String?) -> AccentColorOption {
    guard let seed, !seed.isEmpty else { return .catbird }
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in seed.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    let all = AccentColorOption.allCases
    return all[Int(hash % UInt64(all.count))]
  }

  // MARK: - Body

  var body: some View {
    let resolvedSource = Self.source(
      url: url,
      sizeInPoints: size,
      displayScale: displayScale,
      did: did,
      labels: labels,
      policy: moderationPolicy
    )

    Group {
      switch resolvedSource {
      case .concealed:
        CatbirdAvatarConcealedFill(size: size)
      case .image(let request):
        avatarImage(request)
      case .placeholder:
        fallback
      }
    }
    .frame(width: size, height: size)
    .modifier(AvatarClipModifier(shape: shape))
  }

  @ViewBuilder
  private func avatarImage(_ request: ImageRequest) -> some View {
    if let cached = ImageLoadingManager.cachedImage(for: request) {
      Image(platformImage: cached)
        .resizable()
        .aspectRatio(contentMode: .fill)
    } else {
      LazyImage(request: request) { state in
        if let image = state.image {
          image
            .resizable()
            .aspectRatio(contentMode: .fill)
            .transition(.opacity.animation(.easeOut(duration: 0.18)))
        } else if state.error != nil {
          fallback
        } else {
          CatbirdAvatarLoadingFill()
        }
      }
      .pipeline(ImageLoadingManager.shared.pipeline)
      .priority(.high)
    }
  }

  private var fallback: some View {
    CatbirdAvatarFallback(did: did, displayName: displayName, handle: handle, size: size)
  }
}

/// What an avatar shows until its photo arrives. Deliberately plain: a letter here would flash
/// before every photo.
struct CatbirdAvatarLoadingFill: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Rectangle().fill(theme.border(.subtle))
  }
}

/// Stands in for a picture that moderation conceals, which is never requested.
struct CatbirdAvatarConcealedFill: View {
  let size: CGFloat

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Rectangle()
      .fill(theme.surface(.elevated))
      .overlay {
        Image(systemName: "eye.slash.fill")
          .resizable()
          .aspectRatio(contentMode: .fit)
          .foregroundStyle(theme.text(.tertiary))
          .frame(width: size * 0.45, height: size * 0.45)
      }
  }
}

/// Stands in for an account without a photo, or whose photo failed to load: the first letter of
/// its name on a color tied to the account, or a person symbol when the name is unknown.
/// Fills its frame. Callers that draw their own avatar clip it to their shape.
struct CatbirdAvatarFallback: View {
  let did: String?
  let displayName: String?
  let handle: String?
  let size: CGFloat

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if let initial = CatbirdAvatar.fallbackInitial(displayName: displayName, handle: handle) {
      let palette = CatbirdAvatar.fallbackPalette(
        seed: CatbirdAvatar.fallbackSeed(did: did, displayName: displayName, handle: handle))
      let paletteTheme = CatbirdThemeColors.resolve(
        colorScheme: theme.colorScheme,
        darkThemeMode: theme.darkThemeMode,
        accent: palette,
        isHighContrast: theme.isHighContrast
      )
      Rectangle()
        .fill(paletteTheme.accentChrome)
        .overlay {
          Text(verbatim: initial)
            // The disc keeps its size at large text sizes, so the letter does too.
            .appFont(fixedSize: max(11, size * 0.44), weight: .semibold)
            .foregroundStyle(paletteTheme.onAccent)
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .accessibilityHidden(true)
        }
    } else {
      Rectangle()
        .fill(theme.surface(.elevated))
        .overlay {
          Image(systemName: "person.crop.circle.fill")
            .resizable()
            .aspectRatio(contentMode: .fill)
            .foregroundStyle(theme.accentChrome.opacity(0.55))
            .padding(size * 0.08)
            .accessibilityHidden(true)
        }
    }
  }
}

#if os(iOS)
  extension CatbirdAvatar {
    /// Neutral loading placeholder disc color for UIKit avatar views, matching `CatbirdAvatarLoadingFill`.
    static let loadingBackgroundUIColor: UIColor = UIColor.systemGray.withAlphaComponent(0.2)

    /// `CatbirdAvatarFallback`'s disc and letter colors for UIKit rows. They follow light, dark
    /// and increased contrast by themselves.
    static func fallbackUIColors(seed: String?) -> (disc: UIColor, letter: UIColor) {
      uiPalettes[fallbackPalette(seed: seed)] ?? (.systemGray, .label)
    }

    private static let uiPalettes: [AccentColorOption: (disc: UIColor, letter: UIColor)] =
      Dictionary(
        uniqueKeysWithValues: AccentColorOption.allCases.map { accent in
          (accent, (disc: uiColor(\.accentChrome, accent), letter: uiColor(\.onAccent, accent)))
        })

    private static func uiColor(
      _ role: KeyPath<CatbirdThemeColors, Color>, _ accent: AccentColorOption
    ) -> UIColor {
      func resolved(_ scheme: ColorScheme, _ isHighContrast: Bool) -> UIColor {
        UIColor(
          CatbirdThemeColors.resolve(colorScheme: scheme, accent: accent, isHighContrast: isHighContrast)[keyPath: role]
        )
      }
      let light = resolved(.light, false)
      let lightHighContrast = resolved(.light, true)
      let dark = resolved(.dark, false)
      let darkHighContrast = resolved(.dark, true)
      return UIColor { traits in
        let isHighContrast = traits.accessibilityContrast == .high
        return traits.userInterfaceStyle == .dark
          ? (isHighContrast ? darkHighContrast : dark)
          : (isHighContrast ? lightHighContrast : light)
      }
    }
  }
#endif

private struct AvatarClipModifier: ViewModifier {
  let shape: CatbirdAvatarShape

  @ViewBuilder
  func body(content: Content) -> some View {
    switch shape {
    case .circle:
      content.clipShape(Circle())
    case .squircle(let radius):
      content.clipShape(radius.shape)
    }
  }
}

#Preview("Avatars") {
  VStack(spacing: Space.lg) {
    HStack(spacing: Space.md) {
      CatbirdAvatar(url: nil, displayName: "Alice", size: AvatarSize.xs)
      CatbirdAvatar(url: nil, displayName: "Bob", size: AvatarSize.sm)
      CatbirdAvatar(url: nil, displayName: "Catbird", size: AvatarSize.md)
      CatbirdAvatar(url: nil, displayName: "Dana", size: AvatarSize.lg)
      CatbirdAvatar(url: nil, displayName: "Eve", size: AvatarSize.xl, shape: .squircle(.md))
    }
    CatbirdAvatar(url: nil, size: AvatarSize.lg)
  }
  .padding(Space.screenMargin)
}
