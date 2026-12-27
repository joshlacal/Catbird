#if os(iOS)
  import Foundation
  import OSLog
  import Observation
  import Petrel

  // MARK: - HomeFeedContextModel

  @MainActor
  @Observable
  final class HomeFeedContextModel {
    var generator: AppBskyFeedDefs.GeneratorView?
    var listDetails: AppBskyGraphDefs.ListView?
    var isLiked = false
    var likeRecordURI: ATProtocolURI?
    var isLiking = false
    var isUpdatingMembership = false
    var showingFeedInfo = false
    var showingCopilot = false
    var showingReportSheet = false
    var pendingDedicatedProposal: CopilotProposal?
    var pendingInfoFollowUp: InfoFollowUp?

    /// A sheet that Feed Info asks for. Feed Info closes first and the follow-up sheet opens
    /// once it is gone, because one view cannot present two sheets at the same time.
    enum InfoFollowUp {
      case askCatbird
      case report
    }

    private var baseLikeCount = 0
    private var loadedIdentifier: String?
    private let logger = Logger(subsystem: "blue.catbird", category: "HomeFeedContext")

    var displayedLikeCount: Int {
      max(0, baseLikeCount + (isLiked ? 1 : 0))
    }

    func loadMetadata(for fetchType: FetchType, appState: AppState) async {
      let identifier = fetchType.identifier
      if loadedIdentifier != identifier {
        loadedIdentifier = identifier
        generator = nil
        listDetails = nil
        isLiked = false
        likeRecordURI = nil
        baseLikeCount = 0
      }

      switch fetchType {
      case .feed(let uri):
        await loadFeedMetadata(uri: uri, identifier: identifier, appState: appState)
      case .list(let uri):
        await loadListMetadata(uri: uri, identifier: identifier, appState: appState)
      default:
        break
      }
    }

    private func loadFeedMetadata(uri: ATProtocolURI, identifier: String, appState: AppState) async {
      let uriString = uri.uriString()
      if let cached = appState.feedGeneratorInfoCache.generator(for: uriString) {
        applyGenerator(cached)
        await appState.feedLibraryActions.refresh()
        return
      }
      async let libraryRefresh: Void = appState.feedLibraryActions.refresh()
      if ClusterTrendItem.parseTrendFeedURI(uriString) == nil,
        let client = appState.atProtoClient
      {
        do {
          let view = try await appState.feedGeneratorInfoCache.generator(for: uri, client: client)
          if !Task.isCancelled, loadedIdentifier == identifier {
            applyGenerator(view)
          }
        } catch {
          if !Task.isCancelled, !(error is CancellationError) {
            logger.debug("Failed to load feed generator metadata: \(error.localizedDescription)")
          }
        }
      }
      await libraryRefresh
    }

    private func loadListMetadata(uri: ATProtocolURI, identifier: String, appState: AppState) async {
      await appState.feedLibraryActions.refresh()
      do {
        let details = try await appState.listManager.getListDetails(uri.uriString())
        guard !Task.isCancelled, loadedIdentifier == identifier else { return }
        listDetails = details
      } catch {
        logger.debug("Failed to load list metadata: \(error.localizedDescription)")
      }
    }

    private func applyGenerator(_ view: AppBskyFeedDefs.GeneratorView) {
      generator = view
      guard !isLiking else { return }
      let viewerLike = view.viewer?.like
      isLiked = viewerLike != nil
      likeRecordURI = viewerLike
      let rawCount = max(0, view.likeCount ?? 0)
      baseLikeCount = max(0, rawCount - (viewerLike != nil ? 1 : 0))
    }

    func shareURL(for fetchType: FetchType) -> URL? {
      switch fetchType {
      case .feed(let uri):
        guard let rkey = uri.recordKey else { return nil }
        let authority = generator?.creator.handle.description ?? uri.authority
        guard !authority.isEmpty else { return nil }
        return URL(string: "https://bsky.app/profile/\(authority)/feed/\(rkey)")
      case .list(let uri):
        guard let rkey = uri.recordKey else { return nil }
        let authority = listDetails?.creator.handle.description ?? uri.authority
        guard !authority.isEmpty else { return nil }
        return URL(string: "https://bsky.app/profile/\(authority)/lists/\(rkey)")
      default:
        return nil
      }
    }

    func requestFromInfo(_ followUp: InfoFollowUp) {
      pendingInfoFollowUp = followUp
      showingFeedInfo = false
    }

    func presentPendingInfoFollowUp() {
      guard let followUp = pendingInfoFollowUp else { return }
      pendingInfoFollowUp = nil
      switch followUp {
      case .askCatbird:
        showingCopilot = true
      case .report:
        showingReportSheet = true
      }
    }

    func isDefaultFeed(_ uri: ATProtocolURI, appState: AppState) -> Bool {
      appState.feedLibraryActions.pinnedFeeds.first == uri.uriString()
    }

    func togglePin(uri: ATProtocolURI, appState: AppState) async {
      guard !isUpdatingMembership else { return }
      isUpdatingMembership = true
      defer { isUpdatingMembership = false }
      let isPinned = appState.feedLibraryActions.membership(for: uri) == .pinned
      do {
        _ = try await appState.feedLibraryActions.add(uri, to: isPinned ? .unpinned : .pinned)
        appState.toastManager.show(
          ToastItem(
            message: isPinned
              ? String(localized: "Unpinned feed", comment: "Toast message when a feed is unpinned.")
              : String(localized: "Pinned feed", comment: "Toast message when a feed is pinned."),
            icon: isPinned ? "pin.slash" : "pin.fill"
          )
        )
      } catch {
        logger.error("Toggle pin failed for uri=\(uri.uriString()): \(error.localizedDescription, privacy: .public)")
        let action =
          isPinned
          ? String(localized: "unpin this feed", comment: "Action phrase when unpinning a feed fails")
          : String(localized: "pin this feed", comment: "Action phrase when pinning a feed fails")
        if let message = UserFacingError.message(for: error, action: action) {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    }

    func makeDefault(uri: ATProtocolURI, appState: AppState) async {
      guard !isUpdatingMembership else { return }
      isUpdatingMembership = true
      defer { isUpdatingMembership = false }
      let key = uri.uriString()
      do {
        if appState.feedLibraryActions.membership(for: uri) != .pinned {
          _ = try await appState.feedLibraryActions.add(uri, to: .pinned)
        }
        var reordered = appState.feedLibraryActions.pinnedFeeds.filter { $0 != key }
        reordered.insert(key, at: 0)
        try await appState.feedLibraryActions.reorderPinned(reordered)
        appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Set as default feed",
              comment: "Toast message when setting a feed as the default home feed."
            ),
            icon: "star.fill"
          )
        )
      } catch {
        logger.error(
          "Set default feed failed for uri=\(uri.uriString()): \(error.localizedDescription, privacy: .public)"
        )
        let action = String(
          localized: "set this as your default feed",
          comment: "Action phrase when setting a default feed fails"
        )
        if let message = UserFacingError.message(for: error, action: action) {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    }

    func toggleLike(uri: ATProtocolURI, appState: AppState) async {
      guard !isLiking, let generator, let client = appState.atProtoClient else { return }
      isLiking = true
      defer { isLiking = false }

      if isLiked {
        await unlikeFeed(uri: uri, client: client, appState: appState)
      } else {
        await likeFeed(uri: uri, generator: generator, client: client, appState: appState)
      }
    }
  }

  extension HomeFeedContextModel {
    private func unlikeFeed(uri: ATProtocolURI, client: ATProtoClient, appState: AppState) async {
      guard let likeRecordURI, let rkey = likeRecordURI.recordKey else { return }
      do {
        let did = try await client.getDid()
        let input = ComAtprotoRepoDeleteRecord.Input(
          repo: try ATIdentifier(string: did),
          collection: AppBskyFeedLike.typeNSID,
          rkey: try RecordKey(keyString: rkey)
        )
        let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
        if code == 200 {
          isLiked = false
          self.likeRecordURI = nil
          CatbirdFeedback.play(.unlike)
          appState.feedGeneratorInfoCache.updateLikeState(
            forFeedURI: uri.uriString(),
            likeURI: nil,
            likeCount: displayedLikeCount
          )
        } else {
          appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t unlike this feed. Try again.",
                comment: "Error toast when unliking a feed fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      } catch {
        logger.error("Unlike feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
        if let message = UserFacingError.message(for: error, action: "unlike this feed") {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    }

    private func likeFeed(
      uri: ATProtocolURI,
      generator: AppBskyFeedDefs.GeneratorView,
      client: ATProtoClient,
      appState: AppState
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
          collection: AppBskyFeedLike.typeNSID,
          record: .record(likeRecord)
        )
        let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
        if code == 200 {
          isLiked = true
          likeRecordURI = data?.uri
          CatbirdFeedback.play(.like)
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
          appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t like this feed. Try again.",
                comment: "Error toast when liking a feed fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      } catch {
        logger.error("Like feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
        if let message = UserFacingError.message(for: error, action: "like this feed") {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    }
  }
#endif
