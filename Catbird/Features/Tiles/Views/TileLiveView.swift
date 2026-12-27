import NukeUI
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - TileLiveView

/// Renders an active, sandboxed DASL Web Tile on iOS 18+ and macOS 15.6+
/// inside either an inline feed card (`isExpandedSheet == false`) or an expanded modal sheet.
struct TileLiveView: View {
  let manifest: TileManifest
  let authorDID: String
  let pdsURL: URL
  let iconURL: URL?
  let isExpandedSheet: Bool
  let resourceLoader: TileResourceLoader
  let onExpand: (() -> Void)?
  let onDismiss: (() -> Void)?

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
  @Environment(\.containerViewportSize) private var containerViewportSize

  @State private var containerSize = CGSize(width: 320, height: 360)
  @State private var resolvedHeight: CGFloat
  @State private var loadState: TileWebViewLoadState = .loading
  @State private var activeBridge: TileProtocolBridge?
  @State private var pendingLinkRequest: TilePendingLinkRequest?
  @State private var showsRestrictedFeatureNotice = false

  init(
    manifest: TileManifest,
    authorDID: String,
    pdsURL: URL,
    iconURL: URL? = nil,
    isExpandedSheet: Bool = false,
    resourceLoader: TileResourceLoader = .shared,
    onExpand: (() -> Void)? = nil,
    onDismiss: (() -> Void)? = nil
  ) {
    self.manifest = manifest
    self.authorDID = authorDID
    self.pdsURL = pdsURL
    self.iconURL = iconURL
    self.isExpandedSheet = isExpandedSheet
    self.resourceLoader = resourceLoader
    self.onExpand = onExpand
    self.onDismiss = onDismiss

    let initialLimits = TileSizeLimits(
      minWidth: 320,
      minHeight: TileSizeResolver.sizeFloor,
      maxWidth: 320,
      maxHeight: Self.defaultInlineMaxHeight
    )
    let initialSize = TileSizeResolver.resolveSize(
      sizing: manifest.sizing,
      limits: initialLimits,
      fallback: TileSize(width: 320, height: 360)
    )
    self._resolvedHeight = State(initialValue: CGFloat(initialSize.height))
  }

  init(
    resolved: ResolvedTile,
    iconURL: URL? = nil,
    isExpandedSheet: Bool = false,
    resourceLoader: TileResourceLoader = .shared,
    onExpand: (() -> Void)? = nil,
    onDismiss: (() -> Void)? = nil
  ) {
    self.init(
      manifest: resolved.record.tile,
      authorDID: resolved.authorDID,
      pdsURL: resolved.pdsURL,
      iconURL: iconURL,
      isExpandedSheet: isExpandedSheet,
      resourceLoader: resourceLoader,
      onExpand: onExpand,
      onDismiss: onDismiss
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      TileLiveHeaderBar(
        title: manifest.name,
        iconURL: iconURL,
        isExpandedSheet: isExpandedSheet,
        onExpand: onExpand,
        onDismiss: onDismiss
      )
      CatbirdHairline()
      webViewContainer
      if showsRestrictedFeatureNotice {
        restrictedFeatureNotice
      }
    }
    .modifier(TileLiveChromeModifier(isExpandedSheet: isExpandedSheet))
    .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
      guard newSize.width > 0 else { return }
      if abs(newSize.width - containerSize.width) > 1 || abs(newSize.height - containerSize.height) > 1 {
        containerSize = newSize
      }
    }
    .alert(
      "Open external link?",
      isPresented: linkAlertIsPresented,
      presenting: pendingLinkRequest
    ) { request in
      Button("Open") {
        let target = request
        pendingLinkRequest = nil
        Task { @MainActor in
          let opened = await TileExternalLinkOpener.openInSystemBrowser(target.url)
          activeBridge?.resolvePendingLink(target, opened: opened)
        }
      }
      Button("Cancel", role: .cancel) {
        let target = request
        pendingLinkRequest = nil
        activeBridge?.resolvePendingLink(target, opened: false)
      }
    } message: { request in
      Text(verbatim: Self.linkConfirmationMessage(for: request.url))
    }
  }

  // MARK: - Subviews

  private var restrictedFeatureNotice: some View {
    CatbirdNotice(
      tone: .info,
      title: "Part of this tile is off",
      message: "Catbird turns off 3D graphics, sound effects, storage and WebAssembly in tiles so they can’t reach the network.",
      onDismiss: {
        showsRestrictedFeatureNotice = false
        invalidateFeedRowHeight?()
      }
    )
    .padding(Space.sm)
    .accessibilityIdentifier("webtiles.restrictedNotice")
  }

  private var webViewContainer: some View {
    ZStack {
      TileWebView(
        manifest: manifest,
        authorDID: authorDID,
        pdsURL: pdsURL,
        limits: currentHostLimits,
        isScrollEnabled: isExpandedSheet,
        resourceLoader: resourceLoader,
        capabilities: .standalone,
        onLinkRequest: { request in
          pendingLinkRequest = request
        },
        onSizeChange: { newSize in
          handleTileSizeChange(newSize)
        },
        onRestrictedFeature: {
          showsRestrictedFeatureNotice = true
          invalidateFeedRowHeight?()
        },
        onLoadStateChange: { newState in
          Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
            loadState = newState
          }
        },
        onBridgeReady: { bridge in
          activeBridge = bridge
        }
      )

      if loadState == .loading {
        VStack(spacing: Space.md) {
          BirdSpinner(size: AvatarSize.lg, mood: .neutral)
          Text("Loading tile…")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .padding(Space.lg)
        .catbirdGlass(.regular, in: Radius.md.shape)
      } else if case .failed(let message) = loadState {
        CatbirdNotice(
          tone: .error,
          title: Text("Couldn’t load tile"),
          message: Text(verbatim: message)
        )
        .padding(Space.md)
      }
    }
    .modifier(TileWebViewFrameModifier(isExpandedSheet: isExpandedSheet, resolvedHeight: resolvedHeight))
    .background(catbirdTheme.surface(.card))
  }

  // MARK: - Sizing & Link Helpers

  private var linkAlertIsPresented: Binding<Bool> {
    Binding(
      get: { pendingLinkRequest != nil },
      set: { isPresented in
        if !isPresented, let request = pendingLinkRequest {
          pendingLinkRequest = nil
          activeBridge?.resolvePendingLink(request, opened: false)
        }
      }
    )
  }

  private var currentHostLimits: TileSizeLimits {
    let width = max(TileSizeResolver.sizeFloor, Int(containerSize.width.rounded()))
    if isExpandedSheet {
      let availableHeight = max(
        TileSizeResolver.sizeFloor,
        Int(max(containerSize.height - ControlHeight.lg, 360).rounded())
      )
      return TileSizeLimits(
        minWidth: width,
        minHeight: TileSizeResolver.sizeFloor,
        maxWidth: width,
        maxHeight: availableHeight
      )
    }
    return TileSizeLimits(
      minWidth: width,
      minHeight: TileSizeResolver.sizeFloor,
      maxWidth: width,
      maxHeight: inlineMaxHeight
    )
  }

  private var inlineMaxHeight: Int {
    if let viewportHeight = containerViewportSize?.height, viewportHeight > 0 {
      return max(TileSizeResolver.sizeFloor, min(Int((viewportHeight * 0.65).rounded()), Self.defaultInlineMaxHeight))
    }
    return Self.defaultInlineMaxHeight
  }

  private static let defaultInlineMaxHeight = 560

  private func handleTileSizeChange(_ newSize: TileSize) {
    let nextHeight = CGFloat(newSize.height)
    guard abs(nextHeight - resolvedHeight) > 0.5 else { return }
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      resolvedHeight = nextHeight
    }
    if !isExpandedSheet {
      invalidateFeedRowHeight?()
    }
  }

  /// Formats the native `tp-link` confirmation message showing the host and full un-truncated URL.
  static func linkConfirmationMessage(for url: URL) -> String {
    if let host = url.host, !host.isEmpty {
      return "\(host)\n\n\(url.absoluteString)"
    }
    return url.absoluteString
  }
}

// MARK: - Header Bar

private struct TileLiveHeaderBar: View {
  let title: String
  let iconURL: URL?
  let isExpandedSheet: Bool
  let onExpand: (() -> Void)?
  let onDismiss: (() -> Void)?

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    HStack(spacing: Space.sm) {
      headerIcon

      Text(verbatim: title)
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))
        .lineLimit(1)

      Spacer(minLength: 0)

      if !isExpandedSheet, let onExpand {
        CatbirdIconButton(
          systemImage: "arrow.up.left.and.arrow.down.right",
          label: "Expand Tile",
          kind: .quiet,
          size: .sm,
          action: onExpand
        )
      }

      if let onDismiss {
        CatbirdIconButton(
          systemImage: "xmark",
          label: "Close Tile",
          kind: .quiet,
          size: .sm,
          action: onDismiss
        )
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .background(catbirdTheme.surface(.elevated))
  }

  @ViewBuilder
  private var headerIcon: some View {
    if let iconURL {
      LazyImage(url: iconURL) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          headerIconFallback
        }
      }
      .frame(width: AvatarSize.xs, height: AvatarSize.xs)
      .catbirdClip(.xs)
    } else {
      headerIconFallback
    }
  }

  private var headerIconFallback: some View {
    Image(systemName: "square.grid.2x2.fill")
      .appFont(AppTextRole.caption2)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .frame(width: AvatarSize.xs, height: AvatarSize.xs)
      .accessibilityHidden(true)
  }
}

// MARK: - Layout Modifiers

private struct TileLiveChromeModifier: ViewModifier {
  let isExpandedSheet: Bool
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  func body(content: Content) -> some View {
    if isExpandedSheet {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      content
        .catbirdCard(.embed, radius: embedCornerRadius)
    }
  }
}

private struct TileWebViewFrameModifier: ViewModifier {
  let isExpandedSheet: Bool
  let resolvedHeight: CGFloat

  func body(content: Content) -> some View {
    if isExpandedSheet {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      content
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
    }
  }
}

// MARK: - TileExpandedSheetView

/// Presents a live Web Tile inside standardized `CatbirdSheetChrome` with full viewport scrolling.
struct TileExpandedSheetView: View {
  let resolved: ResolvedTile
  let iconURL: URL?
  let resourceLoader: TileResourceLoader
  let onDismiss: () -> Void

  init(
    resolved: ResolvedTile,
    iconURL: URL? = nil,
    resourceLoader: TileResourceLoader = .shared,
    onDismiss: @escaping () -> Void
  ) {
    self.resolved = resolved
    self.iconURL = iconURL
    self.resourceLoader = resourceLoader
    self.onDismiss = onDismiss
  }

  var body: some View {
    TileLiveView(
      resolved: resolved,
      iconURL: iconURL,
      isExpandedSheet: true,
      resourceLoader: resourceLoader,
      onExpand: nil,
      onDismiss: onDismiss
    )
    .catbirdSheetChrome(detents: [.large], dragIndicator: .visible, cornerRadius: .xl)
  }
}
