import SwiftUI
import Petrel
import OSLog
import Observation

/// A screen wrapper for viewing a specific feed URI outside the main feeds interface.
/// Shows feed details and shared library actions, retaining metadata during refresh.
struct FeedScreen: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Binding var path: NavigationPath

  let uri: ATProtocolURI
  let onShowInHome: (() -> Void)?

  @State private var metadata: FeedScreenMetadata
  @State private var optimisticMembership: FeedLibraryMembership?
  @State private var isShowingLibraryExplanation = false
  @State private var isShowingCopilot = false
  @State private var isShowingReportSheet = false
  @State private var pendingDedicatedProposal: CopilotProposal?
  private let education = FeedDiscoveryEducationStore()
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedScreen")

  init(
    path: Binding<NavigationPath>,
    uri: ATProtocolURI,
    initialGenerator: AppBskyFeedDefs.GeneratorView? = nil,
    initialTitle: String? = nil,
    initialDescription: String? = nil,
    onShowInHome: (() -> Void)? = nil
  ) {
    self._path = path
    self.uri = uri
    self.onShowInHome = onShowInHome
    self._metadata = State(initialValue: FeedScreenMetadata(
      generator: initialGenerator?.uri == uri ? initialGenerator : nil,
      initialTitle: initialTitle,
      initialDescription: initialDescription
    ))
  }

  private var libraryActions: FeedLibraryActions { appState.feedLibraryActions }
  private var actualMembership: FeedLibraryMembership { libraryActions.membership(for: uri) }
  private var displayedMembership: FeedLibraryMembership { optimisticMembership ?? actualMembership }
  private var libraryActionState: FeedLibraryActionState { libraryActions.state(for: uri) }
  private var hasOverflowMenuItems: Bool {
    metadata.generator != nil || onShowInHome != nil || CopilotAvailability.isAvailable
  }

  var body: some View {
    FeedCollectionView.create(
      for: .feed(uri),
      appState: appState,
      navigationPath: $path
    )
    .modifier(FeedHeaderInjector(
      header: headerAnyView
    ))
    .navigationTitle(metadata.resolvedTitle)
    .modifier(FeedScreenTitleDisplayMode())
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        libraryToolbarControl
      }
      if hasOverflowMenuItems {
        ToolbarItem(placement: .primaryAction) {
          overflowMenu
        }
      }
    }
    .onChange(of: actualMembership) { _, newValue in
      if optimisticMembership == newValue {
        optimisticMembership = nil
      }
    }
    .alert("Saved and Pinned", isPresented: $isShowingLibraryExplanation) {
      Button("Got it") {
        education.acknowledge(accountDID: appState.userDID)
      }
    } message: {
      Text("Saved keeps a feed in your library. Pin to Feeds adds it to your pinned feeds without changing your default feed.")
    }
    .sheet(isPresented: $isShowingReportSheet) {
      if let client = appState.atProtoClient, let generatorView = metadata.generator {
        let reportingService = ReportingService(client: client)
        let subject = reportingService.createFeedSubject(uri: generatorView.uri, cid: generatorView.cid)
        ReportFormView(
          reportingService: reportingService,
          subject: subject,
          contentDescription: String(
            localized: "Feed: \(generatorView.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
      }
    }
    .sheet(isPresented: $isShowingCopilot) {
      let feedName = metadata.resolvedTitle
      let feedURI = uri.uriString()
      CatbirdCopilotSheet(
        context: .feed(uri: feedURI, name: feedName),
        onConfirmedAction: { proposal in
          try await CopilotProposalCoordinator.executeConfirmed(
            proposal,
            context: .feed(uri: feedURI, name: feedName),
            expectedAccountDID: appState.userDID,
            appState: appState
          )
          await appState.feedLibraryActions.refresh()
        },
        onDedicatedAction: { proposal in
          pendingDedicatedProposal = proposal
        }
      )
    }
    .onChange(of: isShowingCopilot) { wasShowing, isShowing in
      if wasShowing && !isShowing, let proposal = pendingDedicatedProposal {
        pendingDedicatedProposal = nil
        if case .preparePostDraft(let text) = proposal {
          sceneContext.presentPostComposer(initialText: text)
        }
      }
    }
    .task(id: uri.uriString()) {
      await loadGenerator()
      await appState.feedLibraryActions.refresh()
    }
  }

  // MARK: - Toolbar Controls

  @ViewBuilder
  private var libraryToolbarControl: some View {
    if displayedMembership == .absent {
      Button {
        quickAddFeed()
      } label: {
        Label("Add", systemImage: "plus")
      }
      .disabled(libraryActionState == .saving)
      .accessibilityLabel(
        Text(
          "Add \(metadata.resolvedTitle) to Saved",
          comment: "Accessibility label for adding a custom feed to the saved library — variable is feed name"
        )
      )
      .accessibilityIdentifier("feed.library.add.\(uri.uriString())")
    } else {
      Menu {
        if displayedMembership == .saved {
          Button {
            performLibraryAction(.pinned)
          } label: {
            Label("Pin to Feeds", systemImage: "pin")
          }
        } else if displayedMembership == .pinned {
          Button {
            performLibraryAction(.unpinned)
          } label: {
            Label("Unpin Feed", systemImage: "pin.slash")
          }
        }
        Button(role: .destructive) {
          performLibraryAction(nil)
        } label: {
          Label("Remove from Library", systemImage: "trash")
        }
      } label: {
        if displayedMembership == .pinned {
          Label(
            String(localized: "Pinned", comment: "Status badge indicating a feed is pinned"),
            systemImage: "pin.fill"
          )
        } else {
          Label(
            String(localized: "Saved", comment: "Status badge indicating a feed is saved in the library"),
            systemImage: "checkmark"
          )
        }
      }
      .accessibilityLabel(
        displayedMembership == .pinned
          ? Text("\(metadata.resolvedTitle), Pinned. Manage feed", comment: "Accessibility label for manage menu on a pinned feed — variable is feed name")
          : Text("\(metadata.resolvedTitle), Saved. Manage feed", comment: "Accessibility label for manage menu on a saved feed — variable is feed name")
      )
      .accessibilityIdentifier("feed.library.manage.\(uri.uriString())")
    }
  }

  private var overflowMenu: some View {
    Menu {
      if let onShowInHome {
        Button {
          onShowInHome()
        } label: {
          Label("Show in Home", systemImage: "house")
        }
        .accessibilityIdentifier("feed.discovery.showInHome")

        if CopilotAvailability.isAvailable || metadata.generator != nil {
          Divider()
        }
      }

      if CopilotAvailability.isAvailable {
        Button {
          isShowingCopilot = true
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
      }

      if let generator = metadata.generator {
        Button {
          Task {
            await metadata.toggleLike(uri: uri, appState: appState, logger: logger)
          }
        } label: {
          Label(metadata.likeMenuTitle, systemImage: metadata.isLiked ? "heart.fill" : "heart")
        }
        .disabled(metadata.isLiking)

        if metadata.displayedLikeCount > 0 {
          Button {
            path.append(NavigationDestination.postLikes(generator.uri.uriString()))
          } label: {
            Label("Liked By", systemImage: "person.2")
          }
        }

        if let shareURL = metadata.shareURL {
          ShareLink(item: shareURL) {
            Label("Share Feed", systemImage: "square.and.arrow.up")
          }
        }

        Divider()

        Button(role: .destructive) {
          PlatformHaptics.light()
          isShowingReportSheet = true
        } label: {
          Label("Report Feed", systemImage: "exclamationmark.circle")
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .accessibilityLabel("Feed Options")
    }
  }

  // The UIKit header host retains this child. Read observable metadata in the
  // child body so updates do not depend on replacing the AnyView configuration.
  private var headerAnyView: AnyView? {
    AnyView(FeedScreenMetadataHeader(
      metadata: metadata,
      onRetry: { Task { await loadGenerator() } }
    ))
  }

  // MARK: - Library Actions

  private func quickAddFeed() {
    PlatformHaptics.light()
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      optimisticMembership = .saved
    }
    let feedURI = uri
    let feedTitle = metadata.resolvedTitle
    Task { @MainActor in
      do {
        _ = try await libraryActions.add(feedURI, to: .saved)
        optimisticMembership = nil
        appState.toastManager.show(ToastItem(
          message: String(localized: "Added to Saved", comment: "Toast confirming a custom feed was saved to the library"),
          icon: "checkmark.circle.fill"
        ))
        if !education.hasAcknowledged(accountDID: appState.userDID) {
          isShowingLibraryExplanation = true
        }
      } catch let error as FeedLibraryActionError {
        optimisticMembership = nil
        if case .pendingSync(let message) = error {
          appState.toastManager.show(ToastItem(message: message, icon: "icloud.slash"))
          return
        }
        appState.toastManager.show(ToastItem(
          message: error.localizedDescription,
          icon: "exclamationmark.triangle.fill"
        ))
      } catch {
        optimisticMembership = nil
        appState.toastManager.show(ToastItem(
          message: String(
            localized: "Couldn’t add \(feedTitle). Try again.",
            comment: "Error toast when adding a feed to library fails — variable is the feed display name"
          ),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    }
  }

  private func performLibraryAction(_ destination: FeedLibraryDestination?) {
    PlatformHaptics.light()
    let target: FeedLibraryMembership =
      switch destination {
      case .saved, .unpinned: .saved
      case .pinned: .pinned
      case nil: .absent
      }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      optimisticMembership = target
    }
    let feedURI = uri
    let feedTitle = metadata.resolvedTitle
    Task { @MainActor in
      do {
        if let destination {
          _ = try await libraryActions.add(feedURI, to: destination)
          switch destination {
          case .pinned:
            appState.toastManager.show(ToastItem(
              message: String(localized: "Pinned to Feeds", comment: "Toast confirming a custom feed was pinned"),
              icon: "pin.fill"
            ))
            if !education.hasAcknowledged(accountDID: appState.userDID) {
              isShowingLibraryExplanation = true
            }
          case .unpinned:
            appState.toastManager.show(ToastItem(
              message: String(localized: "Unpinned from Feeds", comment: "Toast confirming a custom feed was unpinned"),
              icon: "pin.slash"
            ))
          case .saved:
            appState.toastManager.show(ToastItem(
              message: String(localized: "Added to Saved", comment: "Toast confirming a custom feed was saved to the library"),
              icon: "checkmark.circle.fill"
            ))
          }
        } else {
          try await libraryActions.remove(feedURI)
          appState.toastManager.show(ToastItem(
            message: String(localized: "Removed from Library", comment: "Toast confirming a custom feed was removed from the library"),
            icon: "trash"
          ))
        }
        optimisticMembership = nil
      } catch let error as FeedLibraryActionError {
        optimisticMembership = nil
        if case .pendingSync(let message) = error {
          appState.toastManager.show(ToastItem(message: message, icon: "icloud.slash"))
          return
        }
        appState.toastManager.show(ToastItem(
          message: error.localizedDescription,
          icon: "exclamationmark.triangle.fill"
        ))
      } catch {
        optimisticMembership = nil
        appState.toastManager.show(ToastItem(
          message: String(
            localized: "Couldn’t update \(feedTitle). Try again.",
            comment: "Error toast when updating feed library status fails — variable is the feed display name"
          ),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    }
  }

  // MARK: - Data

  private func loadGenerator() async {
    guard !metadata.isLoading else { return }
    metadata.isLoading = true
    metadata.error = nil
    let likeGenerationBeforeFetch = metadata.likeMutationGeneration
    defer { metadata.isLoading = false }

    do {
      guard let client = appState.atProtoClient else {
        if metadata.generator == nil {
          metadata.error = String(
            localized: "Couldn’t load this feed’s details. Sign in again and try again.",
            comment: "Error message when feed details fail to load due to missing session"
          )
        }
        return
      }
      let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
      try Task.checkCancellation()
      guard response.responseCode == 200, let data = response.data else {
        if metadata.generator == nil {
          metadata.error = String(
            localized: "Couldn’t load this feed’s details. Try again.",
            comment: "Error message when loading feed details fails"
          )
        }
        return
      }
      metadata.applyGenerator(data.view, expectedLikeGeneration: likeGenerationBeforeFetch)
      appState.feedGeneratorInfoCache.store(data.view, forFeedURI: uri.uriString())
      if metadata.likeMutationGeneration != likeGenerationBeforeFetch {
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: uri.uriString(),
          likeURI: metadata.likeRecordURI,
          likeCount: metadata.displayedLikeCount
        )
      }
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      if metadata.generator == nil {
        metadata.error = UserFacingError.message(for: error, action: "load this feed’s details")
      }
      logger.error("Failed to load generator for uri=\(self.uri.uriString()): \(error.localizedDescription)")
    }
  }
}

/// Shared by the screen and its independently hosted collection header.
@MainActor @Observable
private final class FeedScreenMetadata {
  private static let trendingDID = "did:plc:qrz3lhbyuxbeilrc6nekdqme"
  private static let trendingHandle = "trending.bsky.app"

  var generator: AppBskyFeedDefs.GeneratorView?
  let initialTitle: String?
  let initialDescription: String?
  var isLoading = false
  var error: String?

  var isLiked = false
  var likeRecordURI: ATProtocolURI?
  var isLiking = false
  private(set) var likeMutationGeneration = 0
  private var baseLikeCount = 0

  init(
    generator: AppBskyFeedDefs.GeneratorView?,
    initialTitle: String?,
    initialDescription: String?
  ) {
    self.initialTitle = Self.trimmedNonEmpty(initialTitle)
    self.initialDescription = Self.trimmedNonEmpty(initialDescription)
    if let generator {
      applyGenerator(generator)
    }
  }

  var displayedLikeCount: Int {
    max(0, baseLikeCount + (isLiked ? 1 : 0))
  }

  var resolvedTitle: String {
    if let name = Self.trimmedNonEmpty(generator?.displayName) {
      return name
    }
    if let initialTitle {
      return initialTitle
    }
    return String(localized: "Feed", comment: "Fallback navigation title for a custom feed screen")
  }

  var resolvedDescription: String? {
    Self.trimmedNonEmpty(generator?.description) ?? initialDescription
  }

  var isTrendingFeed: Bool {
    guard let generator else { return false }
    return generator.creator.did.didString().lowercased() == Self.trendingDID
      || generator.creator.handle.description.lowercased() == Self.trendingHandle
  }

  var shareURL: URL? {
    guard let generator, let rkey = generator.uri.recordKey else { return nil }
    return URL(string: "https://bsky.app/profile/\(generator.creator.handle.description)/feed/\(rkey)")
  }

  var likeMenuTitle: String {
    if displayedLikeCount > 0 {
      let formatted = FeedCountFormatter.compact(displayedLikeCount)
      if isLiked {
        return String(
          localized: "Unlike Feed (\(formatted))",
          comment: "Menu action to unlike a custom feed showing its compact like count"
        )
      }
      return String(
        localized: "Like Feed (\(formatted))",
        comment: "Menu action to like a custom feed showing its compact like count"
      )
    }
    if isLiked {
      return String(localized: "Unlike Feed", comment: "Menu action to remove a like from a custom feed")
    }
    return String(localized: "Like Feed", comment: "Menu action to like a custom feed")
  }

  func applyGenerator(_ view: AppBskyFeedDefs.GeneratorView, expectedLikeGeneration: Int? = nil) {
    generator = view
    if let expectedLikeGeneration, expectedLikeGeneration != likeMutationGeneration {
      return
    }
    guard !isLiking else { return }
    let viewerLike = view.viewer?.like
    isLiked = viewerLike != nil
    likeRecordURI = viewerLike
    let rawCount = max(0, view.likeCount ?? 0)
    baseLikeCount = max(0, rawCount - (viewerLike != nil ? 1 : 0))
  }

  func toggleLike(uri: ATProtocolURI, appState: AppState, logger: Logger) async {
    guard !isLiking, let generator else { return }
    PlatformHaptics.light()
    isLiking = true
    defer { isLiking = false }

    guard let client = appState.atProtoClient else { return }
    if isLiked {
      await performUnlike(uri: uri, generator: generator, client: client, appState: appState, logger: logger)
    } else {
      await performLike(uri: uri, generator: generator, client: client, appState: appState, logger: logger)
    }
  }

  private func performLike(
    uri: ATProtocolURI,
    generator: AppBskyFeedDefs.GeneratorView,
    client: ATProtoClient,
    appState: AppState,
    logger: Logger
  ) async {
    do {
      let likeRecord = AppBskyFeedLike(
        subject: ComAtprotoRepoStrongRef(uri: generator.uri, cid: generator.cid),
        createdAt: ATProtocolDate(date: Date()),
        via: nil
      )
      let did = try await client.getDid()
      let input = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: try NSID(nsidString: "app.bsky.feed.like"),
        record: .knownType(likeRecord)
      )
      let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
      if code == 200 {
        isLiked = true
        likeRecordURI = data?.uri
        likeMutationGeneration += 1
        let feedURI = uri.uriString()
        if appState.feedGeneratorInfoCache.generator(for: feedURI) == nil {
          appState.feedGeneratorInfoCache.store(generator, forFeedURI: feedURI)
        }
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: feedURI,
          likeURI: likeRecordURI,
          likeCount: displayedLikeCount
        )
      } else {
        appState.toastManager.show(ToastItem(
          message: String(localized: "Couldn’t like this feed. Try again.", comment: "Error toast when liking a feed fails"),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    } catch {
      logger.error("Like feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "like this feed") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
    }
  }

  private func performUnlike(
    uri: ATProtocolURI,
    generator: AppBskyFeedDefs.GeneratorView,
    client: ATProtoClient,
    appState: AppState,
    logger: Logger
  ) async {
    guard let likeRecordURI, let rkey = likeRecordURI.recordKey else { return }
    do {
      let did = try await client.getDid()
      let input = ComAtprotoRepoDeleteRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: try NSID(nsidString: "app.bsky.feed.like"),
        rkey: try RecordKey(keyString: rkey)
      )
      let responseCode = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
      if responseCode == 200 {
        isLiked = false
        self.likeRecordURI = nil
        likeMutationGeneration += 1
        let feedURI = uri.uriString()
        if appState.feedGeneratorInfoCache.generator(for: feedURI) == nil {
          appState.feedGeneratorInfoCache.store(generator, forFeedURI: feedURI)
        }
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: feedURI,
          likeURI: nil,
          likeCount: displayedLikeCount
        )
      } else {
        logger.error("Unlike feed returned status \(responseCode) for uri=\(uri.uriString())")
        appState.toastManager.show(ToastItem(
          message: String(localized: "Couldn’t remove your like. Try again.", comment: "Error toast when unliking a feed fails"),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    } catch {
      logger.error("Unlike feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "remove your like") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
    }
  }

  private static func trimmedNonEmpty(_ text: String?) -> String? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}

private struct FeedScreenMetadataHeader: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let metadata: FeedScreenMetadata
  let onRetry: () -> Void

  private var showsCreatorMetadata: Bool {
    metadata.generator != nil && !metadata.isTrendingFeed
  }

  private var showsError: Bool {
    metadata.error != nil && metadata.generator == nil
  }

  private var hasContent: Bool {
    metadata.resolvedDescription != nil || showsCreatorMetadata || showsError
  }

  var body: some View {
    if hasContent {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: Space.xs) {
          if let description = metadata.resolvedDescription {
            Text(description)
              .appFont(AppTextRole.callout)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(nil)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }

          if let generator = metadata.generator, !metadata.isTrendingFeed {
            Text(creatorMetadataText(for: generator))
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.tertiary))
              .lineLimit(1)
              .truncationMode(.tail)
          }

          if let error = metadata.error, metadata.generator == nil {
            Text(error)
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
            Button("Try Again", action: onRetry)
              .buttonStyle(.catbird(.quiet, size: .sm))
              .disabled(metadata.isLoading)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.sm)

        CatbirdHairline(extent: .fullWidth)
      }
    }
  }

  private func creatorMetadataText(for generator: AppBskyFeedDefs.GeneratorView) -> String {
    let creatorHandle = generator.creator.handle.description
    let likes = metadata.displayedLikeCount
    guard likes > 0 else {
      return String(
        localized: "by @\(creatorHandle)",
        comment: "Feed creator attribution — variable is the creator's handle"
      )
    }
    if likes < 1_000 {
      return String(
        localized: "by @\(creatorHandle) · \(likes) likes",
        comment: "Feed creator handle and like count — first variable is handle, second is number of likes"
      )
    }
    let formattedLikes = FeedCountFormatter.compact(likes)
    return String(
      localized: "by @\(creatorHandle) · \(formattedLikes) likes",
      comment: "Feed creator handle and abbreviated like count — first variable is handle, second is compact count like 1.2K"
    )
  }
}

/// The feed name is a large title on iOS, matching subscribed feeds on Home.
private struct FeedScreenTitleDisplayMode: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.large)
    #else
    content.toolbarTitleDisplayMode(.inline)
    #endif
  }
}

// MARK: - FeedHeaderInjector

struct FeedHeaderInjector: ViewModifier {
  let header: AnyView?

  func body(content: Content) -> some View {
    content
      .environment(\.feedHeaderView, header)
  }
}

enum FeedHeaderEnvironmentKey: EnvironmentKey {
  static var defaultValue: AnyView? = nil
}

extension EnvironmentValues {
  var feedHeaderView: AnyView? {
    get { self[FeedHeaderEnvironmentKey.self] }
    set { self[FeedHeaderEnvironmentKey.self] = newValue }
  }
}

#Preview("FeedScreen") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    FeedScreen(
      path: $path,
      uri: try! ATProtocolURI(uriString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot")
    )
  }
  .previewWithAuthenticatedState()
}
