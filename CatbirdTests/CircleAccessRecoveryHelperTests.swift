//
//  CircleAccessRecoveryHelperTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

@Suite("Circle access recovery helper", .serialized)
@MainActor
struct CircleAccessRecoveryHelperTests {
  @MainActor
  private final class CallCounter {
    var gatewayCalls = 0
    var appViewCalls = 0
  }

  private let aliceDID = "did:plc:alice"
  private let bobDID = "did:plc:bob"

  private func completeAppViewConsent(_ coordinator: CircleAppViewAuthCoordinator, for did: String) {
    coordinator.beginAuthorizationForTesting(did: did)
    let callback = URL(string: "blue.catbird://oauth/circle-appview?did=\(did)")!
    #expect(coordinator.complete(callback: callback, expectedDID: did))
  }

  private func failAppViewConsent(
    _ coordinator: CircleAppViewAuthCoordinator,
    for did: String? = nil,
    error: String
  ) {
    coordinator.beginAuthorizationForTesting(did: did ?? aliceDID)
    var components = URLComponents(string: "blue.catbird://oauth/circle-appview")!
    components.queryItems = [URLQueryItem(name: "error", value: error)]
    #expect(coordinator.complete(callback: components.url!))
  }

  @Test("Recovers from .expired by running gateway upgrade, AppView consent, and feed reload")
  func recoversFromExpiredWithGatewayAndAppViewConsent() async throws {
    let coordinator = CircleAppViewAuthCoordinator()
    coordinator.confirmGrant(for: aliceDID)

    let item = makeFeedItem(circle: CircleTestFixtures.family, rkey: "p1", text: "Recovered post")
    let transport = MockCircleTransport(feedItems: [item], errorToThrow: CircleError.accessExpired)
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      accountDID: aliceDID,
      cache: CircleFeedCache(),
      authCoordinator: coordinator,
      activeDIDProvider: { [aliceDID] in aliceDID }
    )

    await #expect(throws: CircleError.self) {
      try await model.load()
    }
    #expect(model.accessState == .expired)
    #expect(coordinator.needsAuthorization(for: aliceDID))

    let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
    let counter = CallCounter()

    let outcome = await helper.recover(
      model: model,
      isAccountActive: { [aliceDID] did in did == aliceDID },
      ensureGatewayPermission: {
        counter.gatewayCalls += 1
      },
      authorizeAppView: { did in
        counter.appViewCalls += 1
        self.completeAppViewConsent(coordinator, for: did.didString())
        await transport.setErrorToThrow(nil)
      }
    )

    #expect(outcome == .recovered)
    #expect(counter.gatewayCalls == 1)
    #expect(counter.appViewCalls == 1)
    #expect(model.accessState == .active)
    #expect(model.items.count == 1)
    #expect(coordinator.needsAuthorization(for: aliceDID) == false)
  }

  @Test("Recovers from .needsAuthorization by running gateway upgrade, AppView consent, and feed reload")
  func recoversFromNeedsAuthorizationWithGatewayAndAppViewConsent() async throws {
    let coordinator = CircleAppViewAuthCoordinator()
    let item = makeFeedItem(circle: CircleTestFixtures.family, rkey: "p1", text: "Authorized post")
    let transport = MockCircleTransport(feedItems: [item], errorToThrow: CircleError.authRequired)
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      accountDID: aliceDID,
      cache: CircleFeedCache(),
      authCoordinator: coordinator,
      activeDIDProvider: { [aliceDID] in aliceDID }
    )

    await #expect(throws: CircleError.self) {
      try await model.load()
    }
    #expect(model.accessState == .needsAuthorization)
    #expect(coordinator.needsAuthorization(for: aliceDID))

    let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
    let counter = CallCounter()

    let outcome = await helper.recover(
      model: model,
      isAccountActive: { [aliceDID] did in did == aliceDID },
      ensureGatewayPermission: {
        counter.gatewayCalls += 1
      },
      authorizeAppView: { did in
        counter.appViewCalls += 1
        self.completeAppViewConsent(coordinator, for: did.didString())
        await transport.setErrorToThrow(nil)
      }
    )

    #expect(outcome == .recovered)
    #expect(counter.gatewayCalls == 1)
    #expect(counter.appViewCalls == 1)
    #expect(model.accessState == .active)
    #expect(model.items.count == 1)
  }

  @Test("Skips AppView consent when gateway upgrade alone restores active access")
  func skipsAppViewConsentWhenGatewayUpgradeRestoresAccess() async throws {
    let coordinator = CircleAppViewAuthCoordinator()
    let item = makeFeedItem(circle: CircleTestFixtures.family, rkey: "p1", text: "Gateway restored")
    let transport = MockCircleTransport(feedItems: [item], errorToThrow: CircleError.accessExpired)
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      accountDID: aliceDID,
      cache: CircleFeedCache(),
      authCoordinator: coordinator,
      activeDIDProvider: { [aliceDID] in aliceDID }
    )

    await #expect(throws: CircleError.self) {
      try await model.load()
    }
    #expect(model.accessState == .expired)

    let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
    let counter = CallCounter()

    let outcome = await helper.recover(
      model: model,
      isAccountActive: { [aliceDID] did in did == aliceDID },
      ensureGatewayPermission: {
        await transport.setErrorToThrow(nil)
      },
      authorizeAppView: { _ in
        counter.appViewCalls += 1
      }
    )

    #expect(outcome == .recovered)
    #expect(counter.appViewCalls == 0)
    #expect(model.accessState == .active)
  }

  @Test("Treats CancellationError, GatewayPermissionError.cancelled, and .stateChanged as non-error exits")
  func treatsGatewayCancellationAndStateChangedAsCancelled() async throws {
    let nonErrorCases: [any Error] = [
      CancellationError(),
      GatewayPermissionError.cancelled,
      GatewayPermissionError.stateChanged
    ]

    for thrownError in nonErrorCases {
      let coordinator = CircleAppViewAuthCoordinator()
      let transport = MockCircleTransport(errorToThrow: CircleError.accessExpired)
      let model = CircleFeedModel(
        service: CircleService(transport: transport),
        accountDID: aliceDID,
        cache: CircleFeedCache(),
        authCoordinator: coordinator,
        activeDIDProvider: { [aliceDID] in aliceDID }
      )

      await #expect(throws: CircleError.self) {
        try await model.load()
      }

      let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
      let counter = CallCounter()

      let outcome = await helper.recover(
        model: model,
        isAccountActive: { [aliceDID] did in did == aliceDID },
        ensureGatewayPermission: {
          throw thrownError
        },
        authorizeAppView: { _ in
          counter.appViewCalls += 1
        }
      )

      #expect(outcome == .cancelled)
      #expect(counter.appViewCalls == 0)
      #expect(model.accessState == .expired)
    }
  }

  @Test("Returns failure message when AppView consent fails and remains retryable")
  func surfacesFailureWhenAppViewConsentFails() async throws {
    let coordinator = CircleAppViewAuthCoordinator()
    let item = makeFeedItem(circle: CircleTestFixtures.family, rkey: "p1", text: "Retry post")
    let transport = MockCircleTransport(feedItems: [item], errorToThrow: CircleError.accessExpired)
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      accountDID: aliceDID,
      cache: CircleFeedCache(),
      authCoordinator: coordinator,
      activeDIDProvider: { [aliceDID] in aliceDID }
    )

    await #expect(throws: CircleError.self) {
      try await model.load()
    }

    let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
    let firstOutcome = await helper.recover(
      model: model,
      isAccountActive: { [aliceDID] did in did == aliceDID },
      ensureGatewayPermission: {},
      authorizeAppView: { _ in
        self.failAppViewConsent(coordinator, error: "access_denied")
      }
    )

    #expect(firstOutcome == .failed("access_denied"))
    #expect(model.accessState == .expired)
    #expect(coordinator.needsAuthorization(for: aliceDID))

    // Retrying succeeds after the user completes consent.
    let retryOutcome = await helper.recover(
      model: model,
      isAccountActive: { [aliceDID] did in did == aliceDID },
      ensureGatewayPermission: {},
      authorizeAppView: { did in
        self.completeAppViewConsent(coordinator, for: did.didString())
        await transport.setErrorToThrow(nil)
      }
    )

    #expect(retryOutcome == .recovered)
    #expect(model.accessState == .active)
  }

  @Test("Drops stale completion and skips AppView consent after account switch")
  func dropsStaleCompletionAfterAccountSwitch() async throws {
    let coordinator = CircleAppViewAuthCoordinator()
    let transport = MockCircleTransport(errorToThrow: CircleError.accessExpired)

    final class ActiveAccountHolder: @unchecked Sendable {
      var did: String
      init(_ did: String) { self.did = did }
    }
    let activeAccount = ActiveAccountHolder(aliceDID)

    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      accountDID: aliceDID,
      cache: CircleFeedCache(),
      authCoordinator: coordinator,
      activeDIDProvider: { activeAccount.did }
    )

    await #expect(throws: CircleError.self) {
      try await model.load()
    }
    #expect(model.accessState == .expired)

    let gate = CircleAsyncGate()
    let helper = CircleAccessRecoveryHelper(authCoordinator: coordinator)
    let counter = CallCounter()

    let recoveryTask = Task { @MainActor in
      await helper.recover(
        model: model,
        isAccountActive: { did in activeAccount.did == did },
        ensureGatewayPermission: {
          await gate.enter()
        },
        authorizeAppView: { _ in
          counter.appViewCalls += 1
        }
      )
    }

    await gate.awaitEntry()

    // Switch account while gateway upgrade is suspended.
    activeAccount.did = bobDID
    await gate.release()

    let outcome = await recoveryTask.value
    #expect(outcome == .stale)
    #expect(counter.appViewCalls == 0)
  }
}
