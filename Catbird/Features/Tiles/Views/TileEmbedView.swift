import OSLog
import Petrel
import SwiftUI

// MARK: - TileEmbedView

/// Top-level tap-to-load DASL Web Tile embed orchestrator.
///
/// Renders a zero-network, zero-WebView `TileCardView` while idle; on explicit tap,
/// enforces `useWebViewEmbeds`, runs cross-author moderation preflight and PDS record
/// resolution via `TileRecordResolver`, coordinates single-active inline execution via
/// `ActiveTileCoordinator`, and supports Expand-to-Sheet / sheet-only presentation.
struct TileEmbedView: View {
  private enum Source {
    case reference(TileReference)
    case embedData(TileEmbedData)
  }

  fileprivate enum Phase: Equatable {
    case idle
    case loading
    case inlineLive(ResolvedTile)
    case blocked(String)
    case moderationWarning(String)
    case unavailable(String)
    case error(String)
    case webViewDisabledNotice
  }

  private struct SheetPresentation: Identifiable {
    let id = UUID()
    let resolved: ResolvedTile
  }

  private let source: Source
  private let postID: String
  private let enclosingAuthorDID: String?
  private let presentationMode: TilePresentationMode
  private let resolver: TileRecordResolver
  private let resourceLoader: TileResourceLoader

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.appSettings) private var appSettings
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
  @Environment(AppState.self) private var appState: AppState?
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(ActiveTileCoordinator.self) private var fallbackTileCoordinator: ActiveTileCoordinator?

  @State private var phase: Phase = .idle
  @State private var resolveTask: Task<Void, Never>?
  @State private var sheetPresentation: SheetPresentation?

  private let logger = Logger(subsystem: "blue.catbird", category: "TileEmbedView")

  init(
    reference: TileReference,
    postID: String = "",
    enclosingAuthorDID: String? = nil,
    presentationMode: TilePresentationMode = .inlineWithSheetExpand,
    preloadedRecord: TileRecord? = nil,
    resolver: TileRecordResolver = .shared,
    resourceLoader: TileResourceLoader = .shared
  ) {
    let enriched: TileReference
    if let preloadedRecord, reference.previewTitle == nil {
      enriched = TileReference(
        authority: reference.authority,
        rkey: reference.rkey,
        sourceURL: reference.sourceURL,
        previewTitle: preloadedRecord.tile.name,
        previewDescription: reference.previewDescription ?? preloadedRecord.tile.description,
        previewThumbnailURL: reference.previewThumbnailURL
      )
    } else {
      enriched = reference
    }
    self.source = .reference(enriched)
    self.postID = postID
    self.enclosingAuthorDID = enclosingAuthorDID
    self.presentationMode = presentationMode
    self.resolver = resolver
    self.resourceLoader = resourceLoader
  }

  init(
    tile: TileEmbedData,
    postID: String = "",
    enclosingAuthorDID: String? = nil,
    presentationMode: TilePresentationMode = .inlineWithSheetExpand,
    resolver: TileRecordResolver = .shared,
    resourceLoader: TileResourceLoader = .shared
  ) {
    self.source = .embedData(tile)
    self.postID = postID
    self.enclosingAuthorDID = enclosingAuthorDID
    self.presentationMode = presentationMode
    self.resolver = resolver
    self.resourceLoader = resourceLoader
  }

  var body: some View {
    phaseContent
      .sheet(item: $sheetPresentation) { presentation in
        TileExpandedSheetView(
          resolved: presentation.resolved,
          iconURL: cardIconURL,
          resourceLoader: resourceLoader,
          onDismiss: { sheetPresentation = nil }
        )
      }
      .onChange(of: activeTileCoordinator?.activeInlineTileID) { _, activeID in
        if case .inlineLive = phase, activeID != instanceID {
          collapseInlineTile(notifyCoordinator: false)
        }
      }
      .onChange(of: postID) { _, _ in teardownInline() }
      .onDisappear { teardownInline() }
  }

  @ViewBuilder
  private var phaseContent: some View {
    switch phase {
    case .idle:
      idleCard
    case .loading:
      idleCard.overlay { loadingOverlay }
    case .inlineLive(let resolved):
      TileLiveView(
        resolved: resolved,
        iconURL: cardIconURL,
        isExpandedSheet: false,
        resourceLoader: resourceLoader,
        onExpand: { expandToSheet(resolved) },
        onDismiss: { collapseInlineTile() }
      )
    case .blocked(let reason):
      CatbirdNotice(tone: .error, title: Text("Tile from blocked account"), message: Text(verbatim: reason))
    case .moderationWarning(let reason):
      CatbirdNotice(
        tone: .warning,
        title: Text("Content warning"),
        message: Text(verbatim: reason),
        actionTitle: Text("Load anyway"),
        action: { handleTap(bypassWarning: true) }
      )
    case .unavailable(let message):
      CatbirdNotice(tone: .neutral, message: Text(verbatim: message))
    case .error(let message):
      retryableErrorCard(message: message)
    case .webViewDisabledNotice:
      CatbirdNotice(
        tone: .info,
        title: Text("Web Tiles disabled"),
        message: Text("Enable in-app WebView embeds in Settings to run interactive Web Tiles.")
      )
    }
  }

  @ViewBuilder
  private var idleCard: some View {
    switch source {
    case .reference(let reference):
      TileCardView(
        reference: reference,
        onActivate: { handleTap(bypassWarning: false) },
        onOpenExternalURL: { openExternalBrowser($0) }
      )
    case .embedData(let tile):
      TileCardView(
        tile: tile,
        onActivate: { handleTap(bypassWarning: false) },
        onOpenExternalURL: { openExternalBrowser($0) }
      )
    }
  }

  private var loadingOverlay: some View {
    VStack(spacing: Space.sm) {
      BirdSpinner(size: AvatarSize.lg)
      Text("Loading tile…")
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.primary))
      Button("Cancel", role: .cancel) { cancelLoading() }
        .buttonStyle(.catbird(.quiet, size: .sm))
    }
    .padding(Space.md)
    .catbirdGlass(.regular, in: Radius.md.shape)
  }

  private func retryableErrorCard(message: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdNotice(tone: .warning, title: Text("Couldn’t load tile"), message: Text(verbatim: message))
      HStack(spacing: Space.sm) {
        Button("Try Again") { handleTap(bypassWarning: false) }
          .buttonStyle(.catbird(.tonal, size: .sm))
        if let url = fallbackExternalURL {
          Button("Open in Browser") { openExternalBrowser(url) }
            .buttonStyle(.catbird(.quiet, size: .sm))
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.bottom, Space.md)
    }
    .catbirdCard(.embed)
  }
}

// MARK: - Resolution & Lifecycle

private extension TileEmbedView {
  var activeTileCoordinator: ActiveTileCoordinator? {
    sceneContext?.activeTileCoordinator ?? fallbackTileCoordinator
  }

  var effectiveUseWebViewEmbeds: Bool {
    appState?.appSettings.useWebViewEmbeds ?? appSettings.useWebViewEmbeds
  }

  var tileReference: TileReference? {
    switch source {
    case .reference(let reference):
      return reference
    case .embedData(let tile):
      return TileReference.detect(atURI: tile.uri)
        ?? tile.sourceURL.flatMap { TileReference.detect(url: $0) }
    }
  }

  var fallbackExternalURL: URL? {
    switch source {
    case .reference(let reference): return reference.sourceURL
    case .embedData(let tile): return tile.sourceURL
    }
  }

  var cardIconURL: URL? {
    guard case .embedData(let tile) = source else { return nil }
    return tile.iconURL
  }

  var instanceID: String {
    switch source {
    case .reference(let reference): return "\(postID):\(reference.canonicalATURI)"
    case .embedData(let tile): return "\(postID):\(tile.uri)"
    }
  }

  var directlyResolvedTile: ResolvedTile? {
    guard case .embedData(let tile) = source,
          let manifest = tile.manifest,
          let authorDID = tile.authorDID,
          let pdsURL = tile.pdsURL,
          manifest.resources["/"] != nil
    else { return nil }

    let ref = tileReference ?? TileReference(
      authority: .did(authorDID),
      rkey: tile.recordCID,
      sourceURL: tile.sourceURL,
      previewTitle: tile.name,
      previewDescription: tile.tileDescription,
      previewThumbnailURL: tile.screenshotURL
    )
    return ResolvedTile(
      reference: ref,
      uri: tile.uri,
      authorDID: authorDID,
      pdsURL: pdsURL,
      recordCID: tile.recordCID,
      record: TileRecord(cid: tile.tileCID, tile: manifest, createdAt: Date())
    )
  }

  func handleTap(bypassWarning: Bool) {
    let action = TileEmbedActionPolicy.resolveAction(
      useWebViewEmbeds: effectiveUseWebViewEmbeds,
      presentationMode: presentationMode,
      sourceURL: fallbackExternalURL
    )
    switch action {
    case .openExternalBrowser(let url):
      openExternalBrowser(url)
    case .unavailableNotice:
      setPhase(.webViewDisabledNotice, intent: .enter)
    case .presentSheet:
      startResolution(presentInSheet: true, bypassWarning: bypassWarning)
    case .activateInline:
      startResolution(presentInSheet: false, bypassWarning: bypassWarning)
    }
  }

  func startResolution(presentInSheet: Bool, bypassWarning: Bool) {
    if let localResolved = directlyResolvedTile {
      activate(resolved: localResolved, presentInSheet: presentInSheet)
      return
    }
    guard let reference = tileReference else {
      setPhase(.unavailable(String(localized: "Tile unavailable")), intent: .enter)
      return
    }

    resolveTask?.cancel()
    setPhase(.loading, intent: .instant)

    let client = appState?.atProtoClient
    let policy = moderationPolicy
    let authorFilter = enclosingAuthorDID
    let activeResolver = resolver

    resolveTask = Task { @MainActor in
      do {
        let resolved = try await activeResolver.resolve(
          reference,
          client: client,
          moderationPolicy: policy,
          enclosingAuthorDID: authorFilter,
          bypassWarning: bypassWarning
        )
        guard !Task.isCancelled else { return }
        resolveTask = nil
        activate(resolved: resolved, presentInSheet: presentInSheet)
      } catch is CancellationError {
        resolveTask = nil
        setPhase(.idle, intent: .exit)
      } catch let error as TileResolveError {
        resolveTask = nil
        handleResolveError(error)
      } catch {
        resolveTask = nil
        logger.error("Unexpected tile resolve failure: \(error.localizedDescription, privacy: .public)")
        setPhase(.error(error.localizedDescription), intent: .enter)
      }
    }
  }

  func activate(resolved: ResolvedTile, presentInSheet: Bool) {
    if presentInSheet {
      setPhase(.idle, intent: .exit)
      sheetPresentation = SheetPresentation(resolved: resolved)
    } else {
      activeTileCoordinator?.activate(instanceID)
      setPhase(.inlineLive(resolved), intent: .enter)
      invalidateFeedRowHeight?()
    }
  }

  func handleResolveError(_ error: TileResolveError) {
    switch error {
    case .blockedAuthor(let reason):
      setPhase(.blocked(reason), intent: .enter)
    case .moderationWarning(let reason):
      setPhase(.moderationWarning(reason), intent: .enter)
    case .recordNotFound:
      setPhase(.unavailable(error.localizedDescription), intent: .enter)
    default:
      logger.error("Tile resolution failed: \(error.localizedDescription, privacy: .public)")
      setPhase(.error(error.localizedDescription), intent: .enter)
    }
    invalidateFeedRowHeight?()
  }

  func expandToSheet(_ resolved: ResolvedTile) {
    activeTileCoordinator?.deactivate(instanceID)
    setPhase(.idle, intent: .exit)
    invalidateFeedRowHeight?()
    sheetPresentation = SheetPresentation(resolved: resolved)
  }

  func collapseInlineTile(notifyCoordinator: Bool = true) {
    if notifyCoordinator { activeTileCoordinator?.deactivate(instanceID) }
    setPhase(.idle, intent: .exit)
    invalidateFeedRowHeight?()
  }

  func cancelLoading() {
    resolveTask?.cancel()
    resolveTask = nil
    setPhase(.idle, intent: .exit)
  }

  func teardownInline() {
    resolveTask?.cancel()
    resolveTask = nil
    activeTileCoordinator?.deactivate(instanceID)
    if phase != .idle { phase = .idle }
  }

  func setPhase(_ next: Phase, intent: MotionIntent) {
    Motion.withAnimation(intent, reduceMotion: reduceMotion) { phase = next }
  }

  func openExternalBrowser(_ url: URL) {
    Task { @MainActor in _ = await TileExternalLinkOpener.openInSystemBrowser(url) }
  }
}
