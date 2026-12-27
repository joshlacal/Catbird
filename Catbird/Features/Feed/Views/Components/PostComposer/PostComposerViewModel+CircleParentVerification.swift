import Foundation
import Petrel
import PetrelCatbird

extension PostComposerViewModel {
  /// Verifies and opens a restored Circle reply parent post.
  /// Plaintext Circles pass through when the URI matches; encrypted Circles
  /// (whether indicated by the draft's `circle` or the server's `page.circle`)
  /// must open cleanly through `appState.circlePostOpener()` and return `.post`.
  func verifiedRestoredCircleParent(
    page: CircleThreadPage,
    uriString: String,
    circle: CircleSummary
  ) async -> AppBskyFeedDefs.PostView? {
    let post = page.thread.post
    guard post.uri.uriString() == uriString else { return nil }
    guard circle.isEncrypted || page.circle.isEncrypted else { return post }
    let openingCircle = circle.isEncrypted ? circle : page.circle
    guard let opener = appState.circlePostOpener(),
      case .post(let openedPost, _) = await opener.open(postView: post, circle: openingCircle)
    else { return nil }
    return openedPost.post
  }
}
