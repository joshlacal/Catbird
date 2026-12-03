import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

/// The new one-to-one chat screen: a visible kind switch that defaults sensibly, keeps typed
/// text across a change, opens an existing conversation of the selected kind, and never
/// changes kind on its own once the person has typed or chosen.
@Suite("Direct chat draft: kind rule")
struct DirectChatKindRuleTests {
  @Test("Encrypted is the default only when the person is capable and this account is ready")
  func defaultKind() {
    #expect(DirectChatKindRule.defaultKind(readiness: .ready, capability: .capable) == .encrypted)
    #expect(DirectChatKindRule.defaultKind(readiness: .ready, capability: nil) == .bluesky)
    #expect(DirectChatKindRule.defaultKind(readiness: .ready, capability: .incapable(.missingKEMKey)) == .bluesky)
    #expect(DirectChatKindRule.defaultKind(readiness: .ready, capability: .unknown(.network)) == .bluesky)
    #expect(DirectChatKindRule.defaultKind(readiness: .turnedOff, capability: .capable) == .bluesky)
    #expect(DirectChatKindRule.defaultKind(readiness: .needsIntroduction, capability: .capable) == .bluesky)
  }

  @Test("The encrypted option says checking, available, unavailable or not set up")
  func encryptedOption() {
    #expect(DirectChatKindRule.encryptedOption(readiness: .ready, capability: nil) == .checking)
    #expect(DirectChatKindRule.encryptedOption(readiness: .ready, capability: .capable) == .available)
    #expect(
      DirectChatKindRule.encryptedOption(readiness: .ready, capability: .incapable(.missingKEMKey))
        == .unavailable(reason: NewConversationKindModel.incapableNotice))
    #expect(
      DirectChatKindRule.encryptedOption(readiness: .ready, capability: .unknown(.network))
        == .unavailable(reason: NewConversationKindModel.unknownNotice))
    #expect(DirectChatKindRule.encryptedOption(readiness: .turnedOff, capability: .capable) == .needsSetup(.turnedOff))
  }

  @Test("An encrypted first message needs a capable person; a Bluesky DM needs only text")
  func canSend() {
    #expect(DirectChatKindRule.canSend(kind: .encrypted, text: "Hi", capability: .capable, readiness: .ready, isSending: false))
    #expect(!DirectChatKindRule.canSend(kind: .encrypted, text: "Hi", capability: nil, readiness: .ready, isSending: false))
    #expect(!DirectChatKindRule.canSend(kind: .encrypted, text: "Hi", capability: .capable, readiness: .turnedOff, isSending: false))
    #expect(DirectChatKindRule.canSend(kind: .bluesky, text: "Hi", capability: nil, readiness: .turnedOff, isSending: false))
    #expect(!DirectChatKindRule.canSend(kind: .bluesky, text: "  ", capability: nil, readiness: .ready, isSending: false))
    #expect(!DirectChatKindRule.canSend(kind: .bluesky, text: "Hi", capability: nil, readiness: .ready, isSending: true))
    let tooLong = String(repeating: "a", count: ChatManager.maxMessageGraphemes + 1)
    #expect(!DirectChatKindRule.canSend(kind: .bluesky, text: tooLong, capability: nil, readiness: .ready, isSending: false))
  }
}

@Suite("Direct chat draft: model")
@MainActor
struct DirectChatDraftModelTests {
  final class Spy {
    var capability: MLSChatCapability = .capable
    var readiness: EncryptedChatSelfReadiness = .ready
    var existing: [ChatConversationKind: String] = [:]
    var sendResult: DirectChatSendResult = .opened(conversationID: "new-convo")
    var sent: [(ChatConversationKind, String)] = []
    var carried: [(String, String)] = []
    var capabilityGate: CheckedContinuation<Void, Never>?
    var holdsCapability = false
    var awaitingApproval = false
    var opened: [(ChatConversationKind, String)] = []
    /// Runs while the send is in flight, to stand in for the person typing on.
    var duringSend: (() -> Void)?

    @MainActor
    var services: DirectChatDraftServices {
      DirectChatDraftServices(
        checkCapability: { _ in
          if self.holdsCapability {
            await withCheckedContinuation { self.capabilityGate = $0 }
          }
          return self.capability
        },
        readiness: { self.readiness },
        findExisting: { self.existing[$0] },
        send: { kind, text in
          self.sent.append((kind, text))
          self.duringSend?()
          return self.sendResult
        },
        carryDraft: { text, id in self.carried.append((text, id)) },
        isDeviceAwaitingApproval: { self.awaitingApproval },
        willOpenExisting: { kind, id in self.opened.append((kind, id)) }
      )
    }

    func releaseCapability() {
      capabilityGate?.resume()
      capabilityGate = nil
    }
  }

  @Test("A capable person defaults to encrypted once the check answers")
  func defaultsToEncryptedWhenCapable() async {
    let spy = Spy()
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.selectedKind == .encrypted)
    #expect(model.encryptedOption == .available)
    #expect(model.handover == nil)
  }

  @Test("While checking, the default is Bluesky DM and encrypted shows checking")
  func checkingShowsProgress() async {
    let spy = Spy()
    spy.holdsCapability = true
    let model = DirectChatDraftModel(services: spy.services)
    let load = Task { await model.load() }
    while spy.capabilityGate == nil { await Task.yield() }
    #expect(model.encryptedOption == .checking)
    #expect(model.selectedKind == .bluesky)
    #expect(!model.isSelectionSettled)
    spy.releaseCapability()
    await load.value
    #expect(model.selectedKind == .encrypted)
  }

  @Test("Text typed before the check answers keeps the kind it was typed under")
  func typingFreezesTheDefault() async {
    let spy = Spy()
    spy.holdsCapability = true
    let model = DirectChatDraftModel(services: spy.services)
    let load = Task { await model.load() }
    while spy.capabilityGate == nil { await Task.yield() }
    model.text = "Hello"
    spy.releaseCapability()
    await load.value
    #expect(model.selectedKind == .bluesky)
    #expect(model.text == "Hello")
  }

  @Test("Switching kind keeps the typed text")
  func textSurvivesSwitch() async {
    let spy = Spy()
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    model.text = "See you at six"
    #expect(model.select(.bluesky) == .none)
    #expect(model.selectedKind == .bluesky)
    #expect(model.text == "See you at six")
    #expect(model.select(.encrypted) == .none)
    #expect(model.selectedKind == .encrypted)
    #expect(model.text == "See you at six")
  }

  @Test("Encrypted cannot be selected for a person who cannot receive it")
  func unavailableEncryptedIsNotSelectable() async {
    let spy = Spy()
    spy.capability = .incapable(.missingKEMKey)
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.select(.encrypted) == .none)
    #expect(model.selectedKind == .bluesky)
  }

  @Test("Tapping encrypted when this account is not ready explains instead of selecting")
  func notReadyExplains() async {
    let spy = Spy()
    spy.readiness = .needsIntroduction
    var model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.select(.encrypted) == .presentIntroduction)
    #expect(model.selectedKind == .bluesky)

    spy.readiness = .turnedOff
    model = DirectChatDraftModel(services: spy.services)
    #expect(model.select(.encrypted) == .presentChatSettingsPointer)

    spy.readiness = .accountNotEligible(message: "Not here")
    model = DirectChatDraftModel(services: spy.services)
    #expect(model.select(.encrypted) == .presentAccountNotEligible("Not here"))
    #expect(spy.sent.isEmpty)
  }

  @Test("An existing conversation of the default kind opens, carrying the text")
  func existingDefaultHandsOver() async {
    let spy = Spy()
    spy.existing = [.encrypted: "mls-existing"]
    let model = DirectChatDraftModel(text: "Draft", services: spy.services)
    await model.load()
    #expect(model.handover == .init(kind: .encrypted, conversationID: "mls-existing"))
    #expect(spy.carried.map(\.0) == ["Draft"])
    #expect(spy.carried.map(\.1) == ["mls-existing"])
  }

  @Test("An existing conversation of the other kind waits until that kind is chosen")
  func existingOtherKindOpensOnSwitch() async {
    let spy = Spy()
    spy.existing = [.bluesky: "bsky-existing"]
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.selectedKind == .encrypted)
    #expect(model.handover == nil)
    model.text = "Typed first"
    _ = model.select(.bluesky)
    #expect(model.handover == .init(kind: .bluesky, conversationID: "bsky-existing"))
    #expect(spy.carried.map(\.0) == ["Typed first"])
  }

  @Test("Sending creates the conversation of the selected kind and hands over")
  func sendHandsOver() async {
    let spy = Spy()
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    await model.send("Hello")
    #expect(spy.sent.map(\.0) == [.encrypted])
    #expect(spy.sent.map(\.1) == ["Hello"])
    #expect(model.handover == .init(kind: .encrypted, conversationID: "new-convo"))
  }

  @Test("Text typed while the first message is sending becomes the new chat's draft")
  func textTypedDuringSendIsCarried() async {
    let spy = Spy()
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    spy.duringSend = { model.text = "One more thing" }
    await model.send("Hello")
    #expect(spy.carried.map(\.0) == ["One more thing"])
    #expect(spy.carried.map(\.1) == ["new-convo"])
    #expect(model.handover == .init(kind: .encrypted, conversationID: "new-convo"))
  }

  @Test("Text typed while a send fails follows the unsent message in the field")
  func textTypedDuringFailedSendIsKept() async {
    let spy = Spy()
    spy.sendResult = .failed(message: "Nope")
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    spy.duringSend = { model.text = "One more thing" }
    await model.send("Hello")
    #expect(model.text == "Hello\nOne more thing")
    #expect(spy.carried.isEmpty)
  }

  @Test("Carried text follows a draft already waiting in the chat and is not doubled")
  func carriedDraftMerges() {
    #expect(DirectChatCarriedDraft.merged(existing: nil, carried: "Hi") == "Hi")
    #expect(DirectChatCarriedDraft.merged(existing: "  ", carried: "Hi") == "Hi")
    #expect(DirectChatCarriedDraft.merged(existing: "Unsent", carried: "Hi") == "Unsent\nHi")
    #expect(DirectChatCarriedDraft.merged(existing: "Unsent\nHi", carried: "Hi") == "Unsent\nHi")
  }

  @Test("A failed send keeps the text and the kind")
  func failedSendKeepsText() async {
    let spy = Spy()
    spy.sendResult = .failed(message: "Nope")
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    _ = model.select(.bluesky)
    await model.send("Hello")
    #expect(model.text == "Hello")
    #expect(model.errorMessage == "Nope")
    #expect(model.selectedKind == .bluesky)
    #expect(model.handover == nil)
  }

  @Test("A waiting request keeps the text and offers the chat")
  func waitingRequestOffersChat() async {
    let spy = Spy()
    spy.sendResult = .waiting(conversationID: "pending", notice: "Waiting")
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    await model.send("Hello")
    #expect(model.text == "Hello")
    #expect(model.waitingConversationID == "pending")
    #expect(model.handover == nil)
  }

  @Test("An encrypted send is not attempted while the person cannot receive it")
  func encryptedSendNeedsCapability() async {
    let spy = Spy()
    spy.capability = .unknown(.network)
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.isSendBlocked == false)
    #expect(model.selectedKind == .bluesky)
    await model.send("Hi")
    #expect(spy.sent.map(\.0) == [.bluesky])
  }

  @Test("Restored encrypted text stays under Encrypted while the check runs")
  func restoredEncryptedTextWaitsForCheck() async {
    let spy = Spy()
    spy.holdsCapability = true
    let model = DirectChatDraftModel(text: "Secret plan", textKind: .encrypted, services: spy.services)
    let load = Task { await model.load() }
    while spy.capabilityGate == nil { await Task.yield() }
    #expect(model.selectedKind == .encrypted)
    #expect(model.isSendBlocked)
    #expect(!model.canSend)
    spy.releaseCapability()
    await load.value
    #expect(model.selectedKind == .encrypted)
    #expect(model.canSend)
  }

  @Test("Restored encrypted text never moves into a Bluesky DM on its own")
  func restoredEncryptedTextNeverFallsBack() async {
    let spy = Spy()
    spy.capability = .unknown(.network)
    spy.existing = [.bluesky: "bsky-existing"]
    let model = DirectChatDraftModel(text: "Secret plan", textKind: .encrypted, services: spy.services)
    await model.load()
    #expect(model.selectedKind == .encrypted)
    #expect(model.handover == nil)
    #expect(model.isSendBlocked)
    #expect(spy.carried.isEmpty)
    // Only the person choosing Bluesky DM carries it there.
    _ = model.select(.bluesky)
    #expect(model.handover == .init(kind: .bluesky, conversationID: "bsky-existing"))
    #expect(spy.carried.map(\.0) == ["Secret plan"])
  }

  @Test("A device waiting for approval says so before anything is written")
  func pendingDeviceShownUpFront() async {
    let spy = Spy()
    spy.awaitingApproval = true
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.encryptedOption == .unavailable(reason: ChatFailureMessage.pendingDeviceText))
    #expect(model.selectedKind == .bluesky)
    #expect(model.select(.encrypted) == .none)
    #expect(model.selectedKind == .bluesky)
  }

  @Test("A device waiting for approval cannot send restored encrypted text")
  func pendingDeviceBlocksEncryptedSend() async {
    let spy = Spy()
    spy.awaitingApproval = true
    let model = DirectChatDraftModel(text: "Secret plan", textKind: .encrypted, services: spy.services)
    await model.load()
    #expect(model.selectedKind == .encrypted)
    #expect(model.isSendBlocked)
    await model.send("Secret plan")
    #expect(spy.sent.isEmpty)
  }

  @Test("The background lookup opens nothing; only a handover does")
  func lookupDoesNotOpenExisting() async {
    let spy = Spy()
    spy.existing = [.encrypted: "mls-hidden"]
    spy.capability = .unknown(.network)
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(model.selectedKind == .bluesky)
    #expect(model.handover == nil)
    #expect(spy.opened.isEmpty)
  }

  @Test("Handing over to an existing chat announces it")
  func handoverOpensExisting() async {
    let spy = Spy()
    spy.existing = [.encrypted: "mls-hidden"]
    let model = DirectChatDraftModel(services: spy.services)
    await model.load()
    #expect(spy.opened.map(\.1) == ["mls-hidden"])
    #expect(spy.opened.map(\.0) == [.encrypted])
  }
}

@Suite("Encrypted request classification evidence")
struct MLSRequestClassificationEvidenceTests {
  @Test("A failed request list proves nothing about a conversation")
  func failedListProvesNothing() {
    #expect(!MLSRequestClassificationStore.provesNotIncoming(
      requestsLoaded: false, hasMatchingRequest: false, hasConvo: true))
    #expect(MLSRequestClassificationStore.provesNotIncoming(
      requestsLoaded: true, hasMatchingRequest: false, hasConvo: true))
    #expect(!MLSRequestClassificationStore.provesNotIncoming(
      requestsLoaded: true, hasMatchingRequest: true, hasConvo: true))
    #expect(!MLSRequestClassificationStore.provesNotIncoming(
      requestsLoaded: true, hasMatchingRequest: false, hasConvo: false))
  }
}
