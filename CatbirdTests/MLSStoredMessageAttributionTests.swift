import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

/// Everything read from the message store names its sender. Only notices the app builds itself
/// from engine events appear without one.
@MainActor
@Suite("MLS stored message attribution")
struct MLSStoredMessageAttributionTests {
  private let selfDID = "did:plc:self"
  private let peerDID = "did:plc:maya"
  private let convoID = "convo-attribution"

  private static let backupOff =
    #"{"version":1,"messageType":"system","text":"ignored","historyBackupChange":false,"backupPolicy":1,"noBackup":true}"#

  private func row(_ json: String, sender: String? = nil) -> MLSMessageRow {
    let sender = sender ?? peerDID
    return MLSMessageRow(
      messageId: "m-1", conversationId: convoID, groupId: Data([1]), epoch: 1, seq: 1,
      senderDid: sender, senderDeviceId: "dev-1", plaintextJson: json,
      createdAtMs: 1_750_000_001_000, isOwn: sender == selfDID
    )
  }

  private func source(profile: Bool = true) -> MLSConversationDataSource {
    let source = MLSConversationDataSource(
      conversationId: convoID, currentUserDID: selfDID, appState: nil)
    if profile { source.preloadProfiles(profiles) }
    return source
  }

  private var profiles: [String: MLSProfileEnricher.ProfileData] {
    [peerDID: .init(did: peerDID, handle: "maya.example", displayName: "Maya", avatarURL: nil)]
  }

  private func shown(_ json: String, sender: String? = nil) throws -> MLSMessageAdapter {
    let source = source()
    source.ingestRowsForTesting([row(json, sender: sender)])
    return try #require(source.message(for: "m-1"))
  }

  @Test(
    "System-typed text and notice keys show as the sender's message",
    arguments: [
      "See you at six",
      "device.unrecognized_own",
      "leaf.unexpected_own",
      "leaf.peer_device_added",
      "peer.identity_key_changed",
      "history_boundary.new_member",
      "membership.left",
      "conversation.closed"
    ])
  func systemTextIsAnOrdinaryMessage(text: String) throws {
    let message = try shown(#"{"version":1,"messageType":"system","text":"\#(text)"}"#)
    #expect(!message.isSystemMessage)
    #expect(message.text == text)
    #expect(message.senderDisplayName == "Maya")
  }

  @Test("A window reload keeps the same attribution")
  func windowReload() throws {
    let source = source()
    source.applyWindowReloadForTesting([row(#"{"version":1,"messageType":"system","text":"hello"}"#)])
    #expect(try !#require(source.message(for: "m-1")).isSystemMessage)
    source.applyWindowReloadForTesting([row(Self.backupOff)])
    #expect(try #require(source.message(for: "m-1")).text == "Maya: History backup turned off")
  }

  @Test("A history backup change names who made it and uses fixed wording")
  func historyBackupChange() throws {
    let off = try shown(Self.backupOff)
    #expect(off.isSystemMessage)
    #expect(off.text == "Maya: History backup turned off")
    let turnedOn = Self.backupOff.replacingOccurrences(of: "Change\":false", with: "Change\":true")
    #expect(try shown(turnedOn, sender: selfDID).text == "You: History backup turned on")
  }

  @Test("An incomplete settings frame is an ordinary message")
  func incompleteSettingsFrame() throws {
    let message = try shown(
      #"{"version":1,"messageType":"system","text":"hi","historyBackupChange":false}"#)
    #expect(!message.isSystemMessage)
    #expect(message.text == "hi")
  }

  @Test("Gap rows name the sender of the missing message")
  func gapRows() throws {
    let undecryptable = try shown(#"{"version":1,"messageType":"system","text":"message.undecryptable"}"#)
    #expect(undecryptable.text == "Maya: This message couldn't be decrypted on this device")
    let unavailable = try shown(#"{"version":1,"messageType":"system","text":"message.unavailable"}"#)
    #expect(unavailable.text == "Maya: This message is no longer available")
  }

  @Test("The name follows a profile that loads later")
  func lateProfile() throws {
    let source = source(profile: false)
    source.ingestRowsForTesting([row(Self.backupOff)])
    #expect(try #require(source.message(for: "m-1")).text.hasPrefix(peerDID))
    source.preloadProfiles(profiles)
    #expect(try #require(source.message(for: "m-1")).text == "Maya: History backup turned off")
  }

  @Test("A security notice the app builds has no sender and sits beside a message with the same key")
  func localSecurityNotice() throws {
    let source = source()
    source.ingestRowsForTesting([
      row(#"{"version":1,"messageType":"system","text":"leaf.unexpected_own"}"#)
    ])
    source.applySecurityEvents([
      MLSSecurityChangeEvent(
        sequence: 1, event: .unexpectedOwnLeafAdded(conversationId: convoID, deviceId: "abcd1234ef"))
    ])
    let notices = source.messages.filter { $0.isSystemMessage }
    #expect(notices.count == 1)
    let notice = try #require(notices.first)
    #expect(notice.id.hasPrefix("mls-sec-"))
    #expect(notice.text.contains("abcd1234"))
    #expect(!notice.text.hasPrefix("You: ") && !notice.text.hasPrefix("Maya: "))
    #expect(try !#require(source.message(for: "m-1")).isSystemMessage)
  }

  @Test("Conversation list previews use the same wording")
  func listPreview() throws {
    func preview(_ json: String) -> MLSLastMessagePreview? {
      MLSConversationSummaryCache.extractLastMessagePreview(
        from: [MLSMessageModel(row: row(json), currentUserDID: selfDID)])
    }
    let settings = try #require(preview(Self.backupOff))
    #expect(settings.text == "History backup turned off")
    #expect(settings.senderDID == peerDID)
    let gap = try #require(preview(#"{"version":1,"messageType":"system","text":"message.undecryptable"}"#))
    #expect(gap.text == "This message couldn't be decrypted on this device")
  }
}
