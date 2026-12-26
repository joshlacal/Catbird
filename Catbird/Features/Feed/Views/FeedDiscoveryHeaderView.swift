import OSLog
import Petrel
import SwiftUI

/// A feed in search results: what it is, and a button that adds it. Its other actions open with a
/// long press; they are also in the menu of the feed itself.
struct FeedDiscoveryHeaderView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let feed: AppBskyFeedDefs.GeneratorView
  let onTap: () -> Void

  @State private var isLiking = false
  @State private var liked = false
  @State private var likeUri: ATProtocolURI?
  @State private var didSeedViewerState = false
  /// The server's like count already includes a like the viewer made earlier.
  @State private var countIncludesViewerLike = false
  @State private var isShowingReportSheet = false
  
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedDiscoveryHeaderView")
  
  private var displayedLikeCount: Int? {
    let base = max(0, (feed.likeCount ?? 0) - (countIncludesViewerLike ? 1 : 0))
    let total = base + (liked ? 1 : 0)
    return total > 0 ? total : nil
  }
  
  var body: some View {
    let isStacked = dynamicTypeSize.isAccessibilitySize
    let layout =
      isStacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
      : AnyLayout(HStackLayout(alignment: .top, spacing: Space.md))
    layout {
      previewButton
      FeedLibraryButton(
        feed: feed, size: .compact, showsStatus: true, showsEducation: true, alignsTrailing: !isStacked)
    }
    .contextMenu { menuItems }
    .sheet(isPresented: $isShowingReportSheet) {
      if let client = appState.atProtoClient {
        let reportingService = ReportingService(client: client)
        let subject = reportingService.createFeedSubject(uri: feed.uri, cid: feed.cid)
        ReportFormView(
          reportingService: reportingService,
          subject: subject,
          contentDescription: String(
            localized: "Feed: \(feed.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
      }
    }
    .task(id: feed.uri.uriString()) {
      seedFromFeedViewer()
    }
  }

  /// Preview and library controls stay separate buttons in both arrangements.
  private var previewButton: some View {
    Button(action: onTap) {
      CollectionSummary(
        name: Text(feed.displayName),
        description: feed.description,
        count: displayedLikeCount.map { .likes($0) }
      ) {
        FeedArtwork(feed: feed)
      } byline: {
        Text(
          "by @\(feed.creator.handle.description)",
          comment: "Feed creator attribution — %1$@ is the creator's handle (without @)."
        )
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("feed.discovery.preview.\(feed.uri.uriString())")
  }

  // MARK: - Menu

  @ViewBuilder
  private var menuItems: some View {
    Button {
      if liked { unlikeFeed() } else { likeFeed() }
    } label: {
      Label(liked ? "Unlike" : "Like", systemImage: liked ? "heart.fill" : "heart")
    }
    .disabled(isLiking)

    if let shareURL {
      ShareLink(item: shareURL) {
        Label("Share", systemImage: "square.and.arrow.up")
      }
    }

    Button(role: .destructive) {
      PlatformHaptics.light()
      isShowingReportSheet = true
    } label: {
      Label("Report", systemImage: "exclamationmark.circle")
    }
  }

  // MARK: - Share / Report
  
  private func likeFeed() {
    guard !isLiking, !liked else { return }
    PlatformHaptics.light()
    
    Task {
      do {
        await MainActor.run { isLiking = true }
        guard let client = appState.atProtoClient else { return }
        let postRef = ComAtprotoRepoStrongRef(
          uri: feed.uri,
          cid: feed.cid
        )
        let likeRecord = AppBskyFeedLike(
          subject: postRef,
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
        logger.info("Like feed result: \(code)")
        if code == 200 {
          await MainActor.run {
            liked = true
            if let data {
              likeUri = data.uri
            }
          }
        } else {
          showFailureToast(String(localized: "Couldn’t like this feed. Try again.", comment: "Error toast when liking a feed fails"))
        }
      } catch {
        logger.error("Like feed failed: \(error.localizedDescription)")
        if let message = UserFacingError.message(for: error, action: "like this feed") {
          showFailureToast(message)
        }
      }
      await MainActor.run {
        isLiking = false
      }
    }
  }

  private func unlikeFeed() {
    guard !isLiking, liked else { return }
    PlatformHaptics.light()
    Task {
      do {
        await MainActor.run { isLiking = true }
        guard let client = appState.atProtoClient else { return }
        guard let likeUri = likeUri, let rkey = likeUri.recordKey else {
          await MainActor.run { isLiking = false }
          return
        }
        let did = try await client.getDid()
        let input = ComAtprotoRepoDeleteRecord.Input(
          repo: try ATIdentifier(string: did),
          collection: AppBskyFeedLike.typeNSID,
          rkey: try RecordKey(keyString: rkey)
        )
        let responseCode = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
        if responseCode == 200 {
          await MainActor.run {
            liked = false
            self.likeUri = nil
          }
        } else {
          logger.error("Unlike feed returned status \(responseCode)")
          showFailureToast(String(localized: "Couldn’t remove your like. Try again.", comment: "Error toast when unliking a feed fails"))
        }
      } catch {
        logger.error("Unlike feed failed: \(error.localizedDescription)")
        if let message = UserFacingError.message(for: error, action: "remove your like") {
          showFailureToast(message)
        }
      }
      await MainActor.run { isLiking = false }
    }
  }
  
  /// The feed's bsky.app web link, built from its AT URI (at://did/collection/rkey).
  private var shareURL: URL? {
    guard let rkey = feed.uri.recordKey else { return nil }
    return URL(string: "https://bsky.app/profile/\(feed.creator.handle.description)/feed/\(rkey)")
  }

  private func showFailureToast(_ message: String) {
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }
  
  /// Seed from inline viewer state exposed by Petrel's GeneratorView
  private func seedFromFeedViewer() {
    guard !didSeedViewerState, !liked else { return }
    if let uri = feed.viewer?.like {
      liked = true
      likeUri = uri
      countIncludesViewerLike = true
    }
    didSeedViewerState = true
  }
  
}

#if DEBUG
#Preview("Feed Discovery Header") {
  AsyncPreviewDataContent { appState in
    await PreviewData.popularFeeds(from: appState).first
  } content: { appState, feed in
    NavigationStack {
      ScrollView {
          FeedDiscoveryHeaderView(feed: feed) {}
      }
    }
  }
}
#endif
