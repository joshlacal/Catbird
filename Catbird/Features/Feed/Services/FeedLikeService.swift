import Foundation
import OSLog
import Petrel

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
