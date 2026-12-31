import CatbirdShared
import Foundation
import Testing

@Suite("Share Draft Transactional Staging", .serialized)
@MainActor
struct ShareDraftStagingTests {
  private let accountA = "did:plc:staging-account-a"
  private let accountB = "did:plc:staging-account-b"
  private let queueKey = AppGroupConstants.UserDefaultsKeys.incomingSharedDraftQueue

  @Test func normalStagingKeepsAllImagesAndVideoReadableAfterCleanup() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let coordinator = ShareDraftStagingCoordinator(
      defaults: fixture.defaults,
      containerURL: fixture.containerURL,
      fileManager: fixture.fileManager
    )
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountA))

    let imageOneBytes = Data("image-one-bytes".utf8)
    let imageTwoBytes = Data("image-two-bytes".utf8)
    let videoBytes = Data("video-clip-bytes".utf8)
    let unselectedBytes = Data("unselected-extra".utf8)

    let imageOne = try writeFile("photo-1.jpg", data: imageOneBytes, in: sessionDir)
    let imageTwo = try writeFile("photo-2.jpg", data: imageTwoBytes, in: sessionDir)
    let video = try writeFile("clip.mov", data: videoBytes, in: sessionDir)
    let unselected = try writeFile("dropped.jpg", data: unselectedBytes, in: sessionDir)
    coordinator.trackTemporaryFiles([imageOne, imageTwo, video, unselected])

    let request = ShareDraftStagingRequest(
      accountDID: accountA, text: "Two photos and a video",
      urls: [], imageURLs: [imageOne, imageTwo], videoURLs: [video]
    )
    let result = coordinator.stageAndCommit(request)
    guard case .success = result else {
      Issue.record("Expected staging commit to succeed, got \(result)")
      return
    }

    coordinator.cleanupTemporaryFilesIfUncommitted()

    let payload = try decodeCommittedPayload(from: fixture.defaults)
    #expect(payload.accountDID == accountA)
    #expect(payload.imageURLs.count == 2)
    #expect(payload.videoURLs.count == 1)

    try expectReadableFiles(payload.imageURLs, expectedContents: [imageOneBytes, imageTwoBytes])
    try expectReadableFiles(payload.videoURLs, expectedContents: [videoBytes])
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
    #expect(!FileManager.default.fileExists(atPath: unselected.path))
  }

  @Test func partialMoveFailurePreservesPreviousHandoffAndAllowsRetry() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let (previousData, previousFile) = try seedPreviousHandoff(
      accountDID: accountA, fileName: "photo-1.jpg", in: fixture
    )
    let coordinator = makeCoordinator(in: fixture)
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountA))

    let imageOneBytes = Data("first-image-payload".utf8)
    let imageTwoBytes = Data("second-image-payload".utf8)
    let imageOne = try writeFile("photo-1.jpg", data: imageOneBytes, in: sessionDir)
    let imageTwo = try writeFile("photo-2.jpg", data: imageTwoBytes, in: sessionDir)
    coordinator.trackTemporaryFiles([imageOne, imageTwo])

    fixture.fileManager.failCopyForSourceFileNames = ["photo-2.jpg"]

    let request = ShareDraftStagingRequest(
      accountDID: accountA, text: "Two photos",
      urls: [], imageURLs: [imageOne, imageTwo], videoURLs: []
    )
    let failed = coordinator.stageAndCommit(request)
    #expect(failed == .failure(.fileStagingFailed))
    #expect(!coordinator.hasCommitted)

    // Previous handoff and its referenced file must stay intact.
    #expect(fixture.defaults.data(forKey: queueKey) == previousData)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))

    // Original session files must still exist for retry.
    #expect(try Data(contentsOf: imageOne) == imageOneBytes)
    #expect(try Data(contentsOf: imageTwo) == imageTwoBytes)

    // Retry after transient copy failure resolves and appends without replacing previous handoff.
    fixture.fileManager.failCopyForSourceFileNames = []
    let retried = coordinator.stageAndCommit(request)
    guard case .success = retried else {
      Issue.record("Expected retry after partial move failure to succeed, got \(retried)")
      return
    }

    let entries = PendingSharedDraftQueue.loadEntries(from: fixture.defaults)
    #expect(entries.count == 2)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))
    let payload = try #require(entries.last?.payload)
    #expect(payload.accountDID == accountA)
    try expectReadableFiles(payload.imageURLs, expectedContents: [imageOneBytes, imageTwoBytes])
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
  }

  @Test func accountSwitchHandlesPartialFailureAndKeepsMediaReadableAfterCleanup() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let (previousData, previousFile) = try seedPreviousHandoff(
      accountDID: accountA, fileName: "existing-a.jpg", in: fixture
    )
    let coordinator = makeCoordinator(in: fixture)
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountA))

    let imageOneBytes = Data("switch-image-1".utf8)
    let imageTwoBytes = Data("switch-image-2".utf8)
    let videoBytes = Data("switch-video-1".utf8)
    let imageOne = try writeFile("switch-1.jpg", data: imageOneBytes, in: sessionDir)
    let imageTwo = try writeFile("switch-2.jpg", data: imageTwoBytes, in: sessionDir)
    let video = try writeFile("switch.mov", data: videoBytes, in: sessionDir)
    coordinator.trackTemporaryFiles([imageOne, imageTwo, video])

    fixture.fileManager.failCopyForSourceFileNames = ["switch-2.jpg"]
    let switchedRequest = ShareDraftStagingRequest(
      accountDID: accountB, text: "Switching to account B",
      urls: [], imageURLs: [imageOne, imageTwo], videoURLs: [video]
    )
    #expect(coordinator.stageAndCommit(switchedRequest) == .failure(.fileStagingFailed))
    #expect(fixture.defaults.data(forKey: queueKey) == previousData)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))
    #expect(try Data(contentsOf: imageOne) == imageOneBytes)
    #expect(try Data(contentsOf: imageTwo) == imageTwoBytes)
    #expect(try Data(contentsOf: video) == videoBytes)

    fixture.fileManager.failCopyForSourceFileNames = []
    guard case .success = coordinator.stageAndCommit(switchedRequest) else {
      Issue.record("Expected switched-account retry to succeed")
      return
    }

    let entries = PendingSharedDraftQueue.loadEntries(from: fixture.defaults)
    #expect(entries.count == 2)
    #expect(entries.first?.payload.accountDID == accountA)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))

    let payload = try #require(entries.last?.payload)
    #expect(payload.accountDID == accountB)
    let expectedDirName = try #require(ShareComposerHelpers.sanitizedAccountDirectoryName(for: accountB))
    for urlString in payload.imageURLs + payload.videoURLs {
      let url = try #require(URL(string: urlString))
      #expect(url.path.contains("/Incoming/\(expectedDirName)/"))
    }
    try expectReadableFiles(payload.imageURLs, expectedContents: [imageOneBytes, imageTwoBytes])
    try expectReadableFiles(payload.videoURLs, expectedContents: [videoBytes])
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
  }

  @Test func oversizePayloadExceedingOneMiBPreservesOriginalsAndSucceedsOnRetry() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let (previousData, previousFile) = try seedPreviousHandoff(
      accountDID: accountA, fileName: "prior.jpg", in: fixture
    )
    let coordinator = makeCoordinator(in: fixture)
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountA))

    let imageOneBytes = Data("oversize-image-1".utf8)
    let imageTwoBytes = Data("oversize-image-2".utf8)
    let imageOne = try writeFile("big-1.jpg", data: imageOneBytes, in: sessionDir)
    let imageTwo = try writeFile("big-2.jpg", data: imageTwoBytes, in: sessionDir)
    coordinator.trackTemporaryFiles([imageOne, imageTwo])

    let oversizeText = String(repeating: "a", count: ShareComposerLimits.maxPayloadBytes + 1_024)
    let oversizeRequest = ShareDraftStagingRequest(
      accountDID: accountA, text: oversizeText,
      urls: [], imageURLs: [imageOne, imageTwo], videoURLs: []
    )
    #expect(coordinator.stageAndCommit(oversizeRequest) == .failure(.payloadTooLarge))
    #expect(!coordinator.hasCommitted)

    // Previous handoff and both session originals must remain intact; destination copies must be rolled back.
    #expect(fixture.defaults.data(forKey: queueKey) == previousData)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))
    #expect(try Data(contentsOf: imageOne) == imageOneBytes)
    #expect(try Data(contentsOf: imageTwo) == imageTwoBytes)

    let incomingA = try incomingDirectory(for: accountA, in: fixture.containerURL)
    #expect(!FileManager.default.fileExists(atPath: incomingA.appendingPathComponent("big-1.jpg").path))
    #expect(!FileManager.default.fileExists(atPath: incomingA.appendingPathComponent("big-2.jpg").path))

    // Retry with a normal-sized caption succeeds and keeps both images readable after cleanup.
    let retryRequest = ShareDraftStagingRequest(
      accountDID: accountA, text: "Trimmed caption",
      urls: [], imageURLs: [imageOne, imageTwo], videoURLs: []
    )
    guard case .success = coordinator.stageAndCommit(retryRequest) else {
      Issue.record("Expected retry after trimming oversize payload to succeed")
      return
    }

    let payload = try decodeCommittedPayload(from: fixture.defaults)
    #expect(payload.text == "Trimmed caption")
    try expectReadableFiles(payload.imageURLs, expectedContents: [imageOneBytes, imageTwoBytes])
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
  }

  @Test func uncommittedCleanupRemovesSessionFilesWithoutTouchingCommittedHandoff() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let (previousData, previousFile) = try seedPreviousHandoff(
      accountDID: accountA, fileName: "committed.jpg", in: fixture
    )
    let coordinator = makeCoordinator(in: fixture)
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountA))
    let tempFile = try writeFile("temp.jpg", data: Data("temp".utf8), in: sessionDir)
    coordinator.trackTemporaryFiles([tempFile])

    coordinator.cleanupTemporaryFilesIfUncommitted()

    #expect(!FileManager.default.fileExists(atPath: tempFile.path))
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
    #expect(fixture.defaults.data(forKey: queueKey) == previousData)
    #expect(try Data(contentsOf: previousFile) == Data("previous-handoff-bytes".utf8))
  }
}

// MARK: - Queue & Over-Limit Staging Tests

extension ShareDraftStagingTests {
  @Test func twoSavesInARowBeforeAppOpensKeepBothEntriesAndMediaReadable() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let firstBytes = Data("first-save-image".utf8)
    let secondBytes = Data("second-save-image".utf8)
    let firstSession = try stageSinglePhoto(
      accountDID: accountA, text: "First saved share", data: firstBytes, in: fixture
    )
    let secondSession = try stageSinglePhoto(
      accountDID: accountA, text: "Second saved share", data: secondBytes, in: fixture
    )

    let entries = PendingSharedDraftQueue.loadEntries(from: fixture.defaults)
    #expect(entries.count == 2)
    #expect(entries[0].payload.text == "First saved share")
    #expect(entries[1].payload.text == "Second saved share")
    try expectReadableFiles(entries[0].payload.imageURLs, expectedContents: [firstBytes])
    try expectReadableFiles(entries[1].payload.imageURLs, expectedContents: [secondBytes])
    #expect(!FileManager.default.fileExists(atPath: firstSession.path))
    #expect(!FileManager.default.fileExists(atPath: secondSession.path))
  }

  @Test func overLimitTextStagesIntoPendingQueueUnchanged() throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let coordinator = makeCoordinator(in: fixture)
    let overLimitText = String(repeating: "Long post content! ", count: 25)
    #expect(ShareComposerHelpers.remainingGraphemes(for: overLimitText) < 0)

    let request = ShareDraftStagingRequest(
      accountDID: accountA, text: overLimitText, urls: [], imageURLs: [], videoURLs: []
    )
    guard case .success = coordinator.stageAndCommit(request) else {
      Issue.record("Expected over-limit text staging to succeed")
      return
    }

    let payload = try decodeCommittedPayload(from: fixture.defaults)
    #expect(payload.text == overLimitText)
  }
}

// MARK: - Test Fixture & Helpers

extension ShareDraftStagingTests {
  private struct StagingFixture {
    let suiteName: String
    let defaults: UserDefaults
    let containerURL: URL
    let fileManager: FailingCopyFileManager

    func cleanup() {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: containerURL)
    }
  }

  private final class FailingCopyFileManager: FileManager {
    var failCopyForSourceFileNames: Set<String> = []

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
      if failCopyForSourceFileNames.contains(srcURL.lastPathComponent) {
        throw CocoaError(.fileWriteUnknown)
      }
      try super.copyItem(at: srcURL, to: dstURL)
    }
  }

  private func makeCoordinator(in fixture: StagingFixture) -> ShareDraftStagingCoordinator {
    ShareDraftStagingCoordinator(
      defaults: fixture.defaults,
      containerURL: fixture.containerURL,
      fileManager: fixture.fileManager
    )
  }

  private func stageSinglePhoto(
    accountDID: String, text: String, data: Data, in fixture: StagingFixture
  ) throws -> URL {
    let coordinator = makeCoordinator(in: fixture)
    let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountDID))
    let imageURL = try writeFile("photo.jpg", data: data, in: sessionDir)
    coordinator.trackTemporaryFiles([imageURL])
    let request = ShareDraftStagingRequest(
      accountDID: accountDID, text: text, urls: [], imageURLs: [imageURL], videoURLs: []
    )
    if case .failure(let error) = coordinator.stageAndCommit(request) {
      throw error
    }
    return sessionDir
  }

  private func makeFixture() throws -> StagingFixture {
    let suiteName = "test.share.staging.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let containerURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ShareDraftStagingTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
    return StagingFixture(
      suiteName: suiteName,
      defaults: defaults,
      containerURL: containerURL,
      fileManager: FailingCopyFileManager()
    )
  }

  private func incomingDirectory(for accountDID: String, in containerURL: URL) throws -> URL {
    let dirName = try #require(ShareComposerHelpers.sanitizedAccountDirectoryName(for: accountDID))
    let dir =
      containerURL
      .appendingPathComponent(AppGroupConstants.ContainerPaths.sharedDraftsDirectory, isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
      .appendingPathComponent(dirName, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func writeFile(_ name: String, data: Data, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try data.write(to: url, options: .atomic)
    return url
  }

  private func seedPreviousHandoff(
    accountDID: String,
    fileName: String,
    in fixture: StagingFixture
  ) throws -> (Data, URL) {
    let incomingDir = try incomingDirectory(for: accountDID, in: fixture.containerURL)
    let fileURL = try writeFile(fileName, data: Data("previous-handoff-bytes".utf8), in: incomingDir)
    let previousPayload = SharedIncomingPayload(
      accountDID: accountDID,
      text: "Existing committed draft",
      urls: [],
      imageURLs: [fileURL.absoluteString],
      images: nil,
      videoURLs: []
    )
    let previousEntry = PendingSharedDraftEntry(payload: previousPayload)
    let encoded = try #require(
      SharedIPCSerialization.encode([previousEntry], context: "ShareDraftStagingTests")
    )
    fixture.defaults.set(encoded, forKey: queueKey)
    return (encoded, fileURL)
  }

  private func decodeCommittedPayload(from defaults: UserDefaults) throws -> SharedIncomingPayload {
    let entries = PendingSharedDraftQueue.loadEntries(from: defaults)
    return try #require(entries.last?.payload)
  }

  private func expectReadableFiles(_ urlStrings: [String], expectedContents: [Data]) throws {
    #expect(urlStrings.count == expectedContents.count)
    for (urlString, expected) in zip(urlStrings, expectedContents) {
      let url = try #require(URL(string: urlString))
      #expect(FileManager.default.fileExists(atPath: url.path))
      #expect(try Data(contentsOf: url) == expected)
    }
  }
}
