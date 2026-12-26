import OSLog
import Petrel
import SwiftUI

/// Shared ATProto like/unlike operations for custom feed generators.
@MainActor
enum FeedLikeService {
  private static let logger = Logger(subsystem: "blue.catbird", category: "FeedLikeService")

  static func like(
    feed: AppBskyFeedDefs.GeneratorView,
    appState: AppState
  ) async -> (succeeded: Bool, uri: ATProtocolURI?) {
    CatbirdFeedback.play(.like)
    do {
      guard let client = appState.atProtoClient else { return (false, nil) }
      let record = AppBskyFeedLike(
        subject: ComAtprotoRepoStrongRef(uri: feed.uri, cid: feed.cid),
        createdAt: ATProtocolDate(date: Date()),
        via: nil
      )
      let did = try await client.getDid()
      let input = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: AppBskyFeedLike.typeNSID,
        record: .record(record)
      )
      let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
      if code == 200 {
        return (true, data?.uri)
      }
      appState.toastManager.show(
        ToastItem(
          message: String(
            localized: "Couldn’t like this feed. Try again.",
            comment: "Error toast when liking a feed fails"
          ),
          icon: "exclamationmark.triangle.fill"
        ))
    } catch {
      logger.error("Feed like failed: \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "like this feed") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
    }
    return (false, nil)
  }

  static func unlike(likeURI: ATProtocolURI, appState: AppState) async -> Bool {
    CatbirdFeedback.play(.unlike)
    do {
      guard let client = appState.atProtoClient, let rkey = likeURI.recordKey else { return false }
      let did = try await client.getDid()
      let input = ComAtprotoRepoDeleteRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: AppBskyFeedLike.typeNSID,
        rkey: try RecordKey(keyString: rkey)
      )
      let code = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
      return code == 200
    } catch {
      logger.error("Feed unlike failed: \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "remove your like") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
      return false
    }
  }
}

/// 24-hour posting-pace bar rhythm displayed inside the expandable Velocity drawer.
struct FeedPostingPaceChart: View {
  let summary: FeedPostingPaceSummary
  let isLoading: Bool

  @Environment(\.catbirdTheme) private var theme

  private var peakLabel: String {
    if isLoading {
      return String(localized: "Measuring pace…", comment: "Placeholder while measuring 24-hour posting pace")
    }
    if summary.hasActivity {
      return String(
        localized: "Peak \(summary.peakPostsPerHour) posts/hr",
        comment: "Peak hourly posting rate in 24-hour feed velocity chart"
      )
    }
    return String(localized: "Quiet past 24h", comment: "Label when feed has no posts in the last 24 hours")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text("Posting Pace (24h)")
          .textCase(.uppercase)
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))

        Spacer(minLength: Space.sm)

        Text(peakLabel)
          .appFont(AppTextRole.caption2.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(theme.accentText)
      }

      HStack(alignment: .bottom, spacing: Space.xs) {
        ForEach(Array(summary.normalizedHeights.enumerated()), id: \.offset) { _, ratio in
          let barHeight = max(Space.sm, Space.x3l * ratio)
          let isElevated = summary.hasActivity && ratio >= 0.6
          Radius.xs.shape
            .fill(isElevated ? theme.accentChrome : theme.hue(.sky).wash)
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
        }
      }
      .frame(height: Space.x3l, alignment: .bottom)
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      String(
        localized: "Posting pace over the last 24 hours: \(peakLabel)",
        comment: "VoiceOver summary for the 24-hour posting pace bar chart"
      )
    )
    .accessibilityIdentifier("feed.product.velocityChart")
  }
}
