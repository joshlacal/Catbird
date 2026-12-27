import Foundation
import Testing

@testable import Catbird
@testable import Petrel

@Suite("Profile activity alerts", .serialized)
@MainActor
struct ActivitySubscriptionServiceTests {
  private let target = "did:plc:abcdefghijklmnopqrstuvwx"
  private let other = "did:plc:bcdefghijklmnopqrstuvwxy"
  private let initial = AppBskyNotificationDefs.ActivitySubscription(post: true, reply: false)

  private var initialPage: Data {
    Data(
      """
      {"subscriptions":[
        {"did":"\(target)","handle":"one.alerts.test","viewer":{"activitySubscription":{"post":true,"reply":false}}}
      ]}
      """.utf8)
  }

  private func delayedRefresh(_ account: SwitchRefreshAccount) async throws -> Task<Void, Never> {
    let (events, signal) = AsyncStream<Void>.makeStream()
    account.server.setHold(true, for: "/xrpc/app.bsky.notification.listActivitySubscriptions", signal: signal)
    let read = Task { @MainActor in
      defer { signal.finish() }
      await account.appState.activitySubscriptionService.refreshSubscriptions()
    }
    var iterator = events.makeAsyncIterator()
    let held = await iterator.next() != nil
    try #require(held)
    return read
  }

  @Test("A late refresh retains a confirmed change and includes unrelated profiles", arguments: [true, false])
  func lateListKeepsConfirmedChoice(replies: Bool) async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: SwitchRefreshHarness.uniqueDID("alerts"))
    let service = account.appState.activitySubscriptionService
    account.server.setActivityResponses(list: initialPage)
    await service.refreshSubscriptions()
    try #require(service.subscription(for: target)?.post == true)

    let stalePage = Data(
      """
      {"subscriptions":[
        {"did":"\(target)","handle":"one.alerts.test","viewer":{"activitySubscription":{"post":true,"reply":false}}},
        {"did":"\(other)","handle":"two.alerts.test","viewer":{"activitySubscription":{"post":true,"reply":true}}}
      ]}
      """.utf8)
    let response =
      replies
      ? #"{"subject":"\#(target)","activitySubscription":{"post":false,"reply":true}}"#
      : #"{"subject":"\#(target)"}"#
    account.server.setActivityResponses(list: stalePage, put: Data(response.utf8))
    let read = try await delayedRefresh(account)
    defer { account.server.releaseListActivitySubscriptions() }

    if replies {
      try await service.setSubscription(for: target, posts: false, replies: true)
    } else {
      try await service.clearSubscription(for: target)
    }
    #expect(service.subscription(for: target, fallback: initial)?.post != true)
    account.server.releaseListActivitySubscriptions()
    await read.value

    let displayed = service.subscription(for: target, fallback: initial)
    #expect(displayed?.post != true)
    #expect((displayed?.reply == true) == replies)
    #expect((displayed == nil) == !replies)
    #expect(service.subscriptions.filter { $0.id == target }.count == (replies ? 1 : 0))
    #expect(service.subscription(for: other)?.reply == true)
    #expect(!service.isUpdating(did: target))
  }

  @Test("Use the profile value until a complete lookup confirms absence")
  func partialPageKeepsProfileFallback() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: SwitchRefreshHarness.uniqueDID("alertspage"))
    let service = account.appState.activitySubscriptionService
    #expect(service.subscription(for: target, fallback: initial)?.post == true)
    let partialPage = Data(#"{"cursor":"next","subscriptions":[]}"#.utf8)
    account.server.setActivityResponses(list: partialPage, put: Data(#"{"subject":"\#(target)"}"#.utf8))
    await service.refreshSubscriptions()
    try #require(service.hasLoaded)
    #expect(service.subscription(for: target, fallback: initial)?.post == true)

    try await service.clearSubscription(for: target)
    #expect(service.subscription(for: target, fallback: initial) == nil)
    await service.refreshSubscriptions()
    #expect(service.subscription(for: target, fallback: initial) == nil)
    #expect(service.subscription(for: other, fallback: initial)?.post == true)

    account.server.setActivityResponses(list: Data(#"{"subscriptions":[]}"#.utf8))
    await service.refreshSubscriptions()
    #expect(service.subscription(for: other, fallback: initial) == nil)
  }

  @Test("Replacing the app client clears the account cache and rejects the prior client's list")
  func clientChangeRejectsOldList() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: SwitchRefreshHarness.uniqueDID("alertsclient"))
    let service = account.appState.activitySubscriptionService
    account.server.setActivityResponses(list: initialPage)
    await service.refreshSubscriptions()
    try #require(service.subscription(for: target)?.post == true)
    let read = try await delayedRefresh(account)

    let replacement = SwitchRefreshProtocol.makeServer()
    defer { SwitchRefreshProtocol.release(replacement) }
    let newClient = try await ModerationStateNetworkHook.withProtocol(SwitchRefreshProtocol.self) {
      await ATProtoClient(baseURL: replacement.baseURL)
    }
    account.appState.updateClient(newClient)
    #expect(!service.hasLoaded)
    #expect(!service.isLoading)
    #expect(service.subscription(for: target) == nil)
    #expect(service.subscription(for: target, fallback: initial)?.post == true)
    await service.refreshSubscriptions()
    #expect(replacement.requestCount(suffix: "app.bsky.notification.listActivitySubscriptions") == 1)
    account.server.releaseListActivitySubscriptions()
    await read.value
    #expect(service.hasLoaded)
    #expect(service.subscriptions.isEmpty)
    #expect(service.subscription(for: target, fallback: initial) == nil)
  }

  @Test("An old client's delayed write cannot turn off alerts in a fresh account")
  func clientChangeRejectsOldWrite() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: SwitchRefreshHarness.uniqueDID("alertswrite"))
    let service = account.appState.activitySubscriptionService
    let path = "/xrpc/app.bsky.notification.putActivitySubscription"
    let (events, signal) = AsyncStream<Void>.makeStream()
    account.server.setActivityResponses(list: initialPage, put: Data(#"{"subject":"\#(target)"}"#.utf8))
    account.server.setHold(true, for: path, signal: signal)
    let write = Task { @MainActor in
      defer { signal.finish() }
      try await service.clearSubscription(for: target)
    }
    var iterator = events.makeAsyncIterator()
    let held = await iterator.next() != nil
    try #require(held)
    try #require(service.isUpdating(did: target))

    service.updateClient(account.client)
    await service.refreshSubscriptions()
    account.server.release(path: path)
    await #expect(throws: CancellationError.self) { try await write.value }
    #expect(!service.isUpdating(did: target))
    #expect(service.subscription(for: target)?.post == true)
  }
}
