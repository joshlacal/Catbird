import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Helpers

private actor AsyncGate {
  private var enteredContinuation: CheckedContinuation<Void, Never>?
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  private var hasEntered = false
  private var isReleased = false

  func enterAndWait() async {
    hasEntered = true
    enteredContinuation?.resume()
    enteredContinuation = nil
    if !isReleased {
      await withCheckedContinuation { continuation in
        releaseContinuation = continuation
      }
    }
  }

  func waitUntilEntered() async {
    if !hasEntered {
      await withCheckedContinuation { continuation in
        enteredContinuation = continuation
      }
    }
  }

  func release() {
    isReleased = true
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

// MARK: - GraphError HTTP Status Mapping

@Suite("GraphError HTTP status mapping")
struct GraphErrorHTTPStatusMappingTests {
  @Test("GraphError.serverError conforms to HTTPStatusCarrying and maps 429, 401, and 500")
  func serverStatusMapping() {
    let rateLimited = GraphError.serverError(statusCode: 429)
    #expect((rateLimited as any HTTPStatusCarrying).httpStatusCode == 429)
    #expect(UserFacingError.kind(of: rateLimited) == .rateLimited)
    let rateLimitedMessage = UserFacingError.message(for: rateLimited, action: "follow this account")
    #expect(rateLimitedMessage == "Couldn’t follow this account right now. Wait a moment and try again.")
    #expect(rateLimitedMessage?.contains("429") == false)

    let unauthorized = GraphError.serverError(statusCode: 401)
    #expect((unauthorized as any HTTPStatusCarrying).httpStatusCode == 401)
    #expect(UserFacingError.kind(of: unauthorized) == .signInRequired)
    let unauthorizedMessage = UserFacingError.message(for: unauthorized, action: "follow this account")
    #expect(unauthorizedMessage == "Couldn’t follow this account. Sign in again and try again.")
    #expect(unauthorizedMessage?.contains("401") == false)

    let serverError = GraphError.serverError(statusCode: 500)
    #expect((serverError as any HTTPStatusCarrying).httpStatusCode == 500)
    #expect(UserFacingError.kind(of: serverError) == .server)
    let serverMessage = UserFacingError.message(for: serverError, action: "unfollow this account")
    #expect(serverMessage == "Couldn’t unfollow this account because of a server problem. Try again later.")
    #expect(serverMessage?.contains("500") == false)
  }

  @Test("Non-HTTP GraphError cases map to generic user-facing copy")
  func nonHTTPGraphErrorMapping() {
    let notFound = GraphError.recordNotFound
    #expect(notFound.httpStatusCode == 0)
    #expect(UserFacingError.kind(of: notFound) == .other)
    #expect(
      UserFacingError.message(for: notFound, action: "unblock this account")
        == "Couldn’t unblock this account. Try again."
    )

    let uninitialized = GraphError.clientNotInitialized
    #expect(uninitialized.httpStatusCode == 0)
    #expect(UserFacingError.kind(of: uninitialized) == .other)
  }
}

// MARK: - GraphManager Throwing and Deduplication

@Suite("GraphManager throwing and deduplication")
@MainActor
struct GraphManagerThrowingAndDeduplicationTests {
  private let targetDID = "did:plc:z72i7hdynmk6r22z27h6tvur"
  private let followURIString = "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.graph.follow/3l7nqwxq2gk2a"
  private let blockURIString = "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.graph.block/3l7nqwxq2gk2b"

  @Test("follow throws clientNotInitialized when ATProtoClient is nil")
  func followThrowsWithoutClient() async {
    let manager = GraphManager(atProtoClient: nil)
    do {
      _ = try await manager.follow(did: targetDID)
      Issue.record("Expected GraphError.clientNotInitialized")
    } catch GraphError.clientNotInitialized {
      // Expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("follow throws GraphError.serverError on non-2xx status and leaves cache untouched")
  func followThrowsOnNon2xx() async {
    let manager = GraphManager(atProtoClient: nil)
    manager.createFollowRecordOverride = { _ in (429, nil) }

    do {
      _ = try await manager.follow(did: targetDID)
      Issue.record("Expected GraphError.serverError(429)")
    } catch GraphError.serverError(let statusCode) {
      #expect(statusCode == 429)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    #expect(manager.followingCache[targetDID] == nil)
  }

  @Test("follow throws GraphError.invalidResponse when 2xx response omits record URI")
  func followThrowsOnMissingURI() async {
    let manager = GraphManager(atProtoClient: nil)
    manager.createFollowRecordOverride = { _ in (200, nil) }

    do {
      _ = try await manager.follow(did: targetDID)
      Issue.record("Expected GraphError.invalidResponse")
    } catch GraphError.invalidResponse {
      // Expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("Concurrent follow tap returns false without throwing while active request succeeds")
  func concurrentFollowDeduplicatesWithoutError() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let expectedURI = try ATProtocolURI(uriString: followURIString)
    let gate = AsyncGate()

    manager.createFollowRecordOverride = { _ in
      await gate.enterAndWait()
      return (200, expectedURI)
    }

    let did = targetDID
    let firstTask = Task { @MainActor in
      try await manager.follow(did: did)
    }

    await gate.waitUntilEntered()
    let duplicateResult = try await manager.follow(did: did)
    #expect(duplicateResult == false)

    await gate.release()
    let firstResult = try await firstTask.value
    #expect(firstResult == true)
    #expect(manager.followingCache[did] == expectedURI)
  }

  @Test("unfollowByUri throws GraphError.serverError on non-2xx status")
  func unfollowByUriThrowsOnNon2xx() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let followURI = try ATProtocolURI(uriString: followURIString)
    manager.deleteFollowRecordOverride = { _ in 500 }

    do {
      try await manager.unfollowByUri(followingUri: followURI)
      Issue.record("Expected GraphError.serverError(500)")
    } catch GraphError.serverError(let statusCode) {
      #expect(statusCode == 500)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("unfollow throws GraphError.serverError on non-2xx profile lookup and recordNotFound when missing")
  func unfollowThrowsOnProfileErrors() async {
    let manager = GraphManager(atProtoClient: nil)
    manager.fetchProfileViewerOverride = { _ in (401, following: nil, blocking: nil) }

    do {
      _ = try await manager.unfollow(did: targetDID)
      Issue.record("Expected GraphError.serverError(401)")
    } catch GraphError.serverError(let statusCode) {
      #expect(statusCode == 401)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    manager.fetchProfileViewerOverride = { _ in (200, following: nil, blocking: nil) }

    do {
      _ = try await manager.unfollow(did: targetDID)
      Issue.record("Expected GraphError.recordNotFound")
    } catch GraphError.recordNotFound {
      // Expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("unblock throws on non-2xx profile, missing block record, and non-2xx deleteRecord")
  func unblockThrowsOnFailures() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let blockURI = try ATProtocolURI(uriString: blockURIString)

    manager.fetchProfileViewerOverride = { _ in (503, following: nil, blocking: nil) }
    do {
      _ = try await manager.unblock(did: targetDID)
      Issue.record("Expected GraphError.serverError(503)")
    } catch GraphError.serverError(let statusCode) {
      #expect(statusCode == 503)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    manager.fetchProfileViewerOverride = { _ in (200, following: nil, blocking: nil) }
    do {
      _ = try await manager.unblock(did: targetDID)
      Issue.record("Expected GraphError.recordNotFound")
    } catch GraphError.recordNotFound {
      // Expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    manager.fetchProfileViewerOverride = { _ in (200, following: nil, blocking: blockURI) }
    manager.deleteBlockRecordOverride = { _ in 500 }
    do {
      _ = try await manager.unblock(did: targetDID)
      Issue.record("Expected GraphError.serverError(500)")
    } catch GraphError.serverError(let statusCode) {
      #expect(statusCode == 500)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("Concurrent unblock tap returns false without throwing while active request succeeds")
  func concurrentUnblockDeduplicatesWithoutError() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let blockURI = try ATProtocolURI(uriString: blockURIString)
    let gate = AsyncGate()

    manager.fetchProfileViewerOverride = { _ in (200, following: nil, blocking: blockURI) }
    manager.deleteBlockRecordOverride = { _ in
      await gate.enterAndWait()
      return 200
    }

    let did = targetDID
    let firstTask = Task { @MainActor in
      try await manager.unblock(did: did)
    }

    await gate.waitUntilEntered()
    let duplicateResult = try await manager.unblock(did: did)
    #expect(duplicateResult == false)

    await gate.release()
    let firstResult = try await firstTask.value
    #expect(firstResult == true)
  }
}

// MARK: - ToastManager Error Helper

@Suite("ToastManager error helper")
@MainActor
struct ToastManagerErrorHelperTests {
  @Test("showError suppresses CancellationError and URLError.cancelled")
  func suppressesCancellations() {
    let toastManager = ToastManager()
    defer { toastManager.dismiss() }

    toastManager.showError(CancellationError(), action: "follow this account")
    #expect(toastManager.currentToast == nil)

    toastManager.showError(URLError(.cancelled), action: "follow this account")
    #expect(toastManager.currentToast == nil)
  }

  @Test("showError presents warning toast formatted with UserFacingError")
  func presentsFormattedWarningToast() {
    let toastManager = ToastManager()
    defer { toastManager.dismiss() }

    toastManager.showError(GraphError.serverError(statusCode: 429), action: "follow this account")
    #expect(toastManager.currentToast?.icon == "exclamationmark.triangle.fill")
    #expect(
      toastManager.currentToast?.message
        == "Couldn’t follow this account right now. Wait a moment and try again."
    )

    toastManager.showError(GraphError.serverError(statusCode: 401), action: "unblock this account")
    #expect(toastManager.currentToast?.icon == "exclamationmark.triangle.fill")
    #expect(
      toastManager.currentToast?.message
        == "Couldn’t unblock this account. Sign in again and try again."
    )

    toastManager.showError(GraphError.serverError(statusCode: 500), action: "bookmark this post")
    #expect(toastManager.currentToast?.icon == "exclamationmark.triangle.fill")
    #expect(
      toastManager.currentToast?.message
        == "Couldn’t bookmark this post because of a server problem. Try again later."
    )
  }
}
