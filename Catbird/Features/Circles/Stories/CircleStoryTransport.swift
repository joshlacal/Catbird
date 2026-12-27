import Foundation
import Petrel

/// Transports without story support (test doubles, the E2E harness) refuse
/// loudly instead of silently succeeding.
extension CircleTransport {
  private var storiesUnsupported: CircleStoryError { .unavailable }

  func listStories(space: SpaceRef?, cursor: String?) async throws -> CircleStoryPage {
    throw storiesUnsupported
  }

  func putStoryHalf(_ upload: CircleStoryHalfUpload) async throws { throw CircleStoryWriteError.rejected }

  func getStoryHalf(space: SpaceRef, story: ATProtocolURI) async throws -> CircleStoryHalf {
    throw storiesUnsupported
  }

  func endStory(space: SpaceRef, story: ATProtocolURI) async throws { throw storiesUnsupported }

  func uploadStoryPicture(_ ciphertext: Data) async throws -> Blob { throw storiesUnsupported }

  func publishStoryRecord(space: SpaceRef, story: ATProtocolURI, recordJSON: String) async throws {
    throw CircleStoryWriteError.rejected
  }

  func storyRecordExists(space: SpaceRef, story: ATProtocolURI) async throws -> Bool {
    throw storiesUnsupported
  }

  func storyRecords(space: SpaceRef, cursor: String?) async throws
    -> (records: [CircleStoryStoredRecord], cursor: String?)
  {
    throw storiesUnsupported
  }

  func deleteStoryRecord(space: SpaceRef, story: ATProtocolURI) async throws {
    throw storiesUnsupported
  }

  func deleteStoryRecords(space: SpaceRef, stories: [ATProtocolURI]) async throws {
    for story in stories {
      try Task.checkCancellation()
      try await deleteStoryRecord(space: space, story: story)
    }
  }

  func storyMedia(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    throw storiesUnsupported
  }
}
