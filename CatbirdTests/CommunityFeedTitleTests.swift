import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Community feed titles")
@MainActor
struct CommunityFeedTitleTests {
  private let topicID = "c105_swift62"
  private var link: String { ClusterTrendItem.feedURIPrefix + topicID }

  private func placeholder() -> FeedScreenMetadata {
    FeedScreenMetadata(generator: nil, initialTitle: "Earlier title", initialDescription: "Earlier summary")
  }

  private func response(
    id: String? = nil,
    feed: String? = nil,
    unauthenticated: Bool = false
  ) -> ClusterTrendFeedOutput {
    .init(
      trendId: id ?? topicID,
      trend: .init(
        trendId: topicID, dedupKey: "swift", communityId: 105, communityLabel: "Swift",
        displayName: "Latest title", description: "<b>Current</b> discussion", label: "Swift",
        feedUri: feed, metrics: .init(authors6h: 3, posts6h: 7)),
      feed: [], unauthenticated: unauthenticated)
  }

  @Test("The seeded title stays visible until the same topic refreshes")
  func refresh() async throws {
    let metadata = placeholder()
    let uri = try ATProtocolURI(uriString: link)
    var seeded: [String] = []
    await FeedScreenCoordinator.loadClusterTrendPlaceholder(
      uri: uri, metadata: metadata,
      isCurrent: { true },
      fetch: { id in
        #expect(id == topicID)
        #expect(metadata.isLoading)
        #expect(metadata.resolvedTitle == "Earlier title")
        return response()
      },
      seed: { seeded.append($0.resolvedDisplayName) })
    #expect(metadata.resolvedTitle == "Latest title")
    #expect(metadata.resolvedDescription == "Current discussion")
    #expect(!metadata.isLoading)
    #expect(seeded == ["Latest title"])
  }

  @Test("A switched viewer or a cancelled request cannot update the title or seed the feed cache")
  func interruptedRefresh() async throws {
    let uri = try ATProtocolURI(uriString: link)
    for cancel in [false, true] {
      let metadata = placeholder()
      var active = true
      let request = Task { @MainActor in
        await FeedScreenCoordinator.loadClusterTrendPlaceholder(
          uri: uri, metadata: metadata,
          isCurrent: { active },
          fetch: { _ in
            if cancel {
              withUnsafeCurrentTask { $0?.cancel() }
            } else {
              active = false
            }
            return response()
          },
          seed: { _ in Issue.record("Interrupted refresh seeded the feed cache") })
      }
      await request.value
      #expect(metadata.resolvedTitle == "Earlier title")
      #expect(metadata.resolvedDescription == "Earlier summary")
      #expect(!metadata.isLoading)
    }
  }

  @Test("An ordinary feed, a malformed link or an inactive viewer never starts a topic lookup")
  func invalidRequest() async throws {
    for raw in [
      "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/discover",
      ClusterTrendItem.feedURIPrefix + "x", link
    ] {
      let metadata = placeholder()
      let uri = try ATProtocolURI(uriString: raw)
      await FeedScreenCoordinator.loadClusterTrendPlaceholder(
        uri: uri, metadata: metadata, isCurrent: { raw != link },
        fetch: { _ in
          Issue.record("Unexpected community feed lookup")
          return response()
        },
        seed: { _ in Issue.record("Unrelated feed was relabeled") })
      #expect(metadata.resolvedTitle == "Earlier title")
    }
  }

  @Test("Missing, unrelated or malformed community data cannot rename the opened feed")
  func mismatchedResponse() async throws {
    let uri = try ATProtocolURI(uriString: link)
    let invalid: [ClusterTrendFeedOutput] = [
      .init(trendId: topicID, feed: []), response(id: "other"), response(unauthenticated: true),
      response(feed: ""), response(feed: "malformed"), response(feed: ClusterTrendItem.feedURIPrefix + "other"),
      response(feed: "at://did:plc:other/app.bsky.feed.generator/discover")
    ]
    for output in invalid {
      let metadata = placeholder()
      await FeedScreenCoordinator.loadClusterTrendPlaceholder(
        uri: uri, metadata: metadata, isCurrent: { true }, fetch: { _ in output },
        seed: { _ in Issue.record("Invalid response seeded the feed cache") })
      #expect(metadata.resolvedTitle == "Earlier title")
      #expect(!metadata.isLoading)
    }
  }
}
