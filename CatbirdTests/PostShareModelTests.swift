#if os(iOS)
  import Foundation
  import Testing

  @testable import Catbird

  private struct PostShareStubError: Error {}

  @Suite("Post share sending")
  @MainActor
  struct PostShareModelTests {
    @MainActor
    private final class Recorder {
      var isOriginValid = true
      var isOnline = true
      var failuresLeft = 0
      var bluesky: [(chat: String, note: String)] = []
      var encrypted: [PostShareTarget.Route] = []
      var messageIDs: [String] = []
      var bodies: [String] = []
      var likes = 0
      var resolved: [String] = []
      var prepared: [PostShareTarget.Route] = []
      var announcements: [PostShareAnnouncement] = []
      var refreshed: [String] = []
      var attempts = EncryptedShareAttempts()
      var onSend: () -> Void = {}

      func attempt() throws {
        onSend()
        guard failuresLeft > 0 else { return }
        failuresLeft -= 1
        throw PostShareStubError()
      }

      func makeModel() -> PostShareModel {
        PostShareModel(
          services: PostShareModel.Services(
            isOriginValid: { self.isOriginValid },
            isOnline: { self.isOnline },
            prepare: { self.prepared.append($0.route) },
            sendBluesky: { chat, note in
              self.bluesky.append((chat, note))
              try self.attempt()
            },
            encryptedBody: { "\($0) \(self.likes) likes" },
            sendEncrypted: { chat, messageID, body in
              self.encrypted.append(.encrypted(conversationID: chat))
              self.messageIDs.append(messageID)
              self.bodies.append(body)
              try self.attempt()
            },
            resolvePerson: { did in
              self.resolved.append(did)
              return "new-chat"
            },
            failureMessage: { ($0 as? PostShareSendError)?.message ?? "Not sent." },
            announce: { self.announcements.append($0) },
            refreshEncrypted: { self.refreshed.append($0) }
          ),
          attempts: attempts
        )
      }

      var sentRoutes: [PostShareTarget.Route] {
        announcements.compactMap { if case .sent(_, let route) = $0 { route } else { nil } }
      }
    }

    private func target(_ route: PostShareTarget.Route, unavailable: String? = nil) -> PostShareTarget {
      PostShareTarget(
        route: route, title: "Maya", subtitle: nil, avatar: .group([], imageData: nil), lastActivity: nil,
        searchTerms: [], unavailableReason: unavailable)
    }

    @Test("Picking a chat only selects it")
    func pickingDoesNotSend() {
      let recorder = Recorder()
      let model = recorder.makeModel()
      let chat = target(.bluesky(conversationID: "a"))
      #expect(!model.canSend)
      model.toggle(chat)
      #expect(model.selected == chat)
      #expect(model.canSend)
      #expect(recorder.prepared == [chat.route])
      #expect(recorder.bluesky.isEmpty)
      model.toggle(chat)
      #expect(model.selected == nil)
      #expect(!model.canSend)
    }

    @Test("A chat that can't receive a post can't be picked")
    func unavailableTarget() {
      let model = Recorder().makeModel()
      model.toggle(target(.bluesky(conversationID: "a"), unavailable: "This chat is locked"))
      #expect(model.selected == nil)
    }

    @Test("Sends once with a trimmed message and says where it went")
    func sendsToBluesky() async {
      let recorder = Recorder()
      let model = recorder.makeModel()
      model.toggle(target(.bluesky(conversationID: "a")))
      model.note = "  look at this \n"
      model.send()
      model.send()
      await model.waitForSend()
      #expect(model.phase == .sent)
      #expect(recorder.bluesky.map(\.chat) == ["a"])
      #expect(recorder.bluesky.map(\.note) == ["look at this"])
      #expect(recorder.sentRoutes == [.bluesky(conversationID: "a")])
      model.send()
      await model.waitForSend()
      #expect(recorder.bluesky.count == 1, "A sent post must not go twice")
    }

    @Test("A failed send keeps the chat and message, shows why, and can be retried")
    func failureKeepsEverything() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      let model = recorder.makeModel()
      model.toggle(target(.bluesky(conversationID: "a")))
      model.note = "hello"
      model.send()
      await model.waitForSend()
      #expect(model.phase == .failed("Not sent."))
      #expect(model.note == "hello")
      #expect(model.selected != nil)
      #expect(recorder.announcements.isEmpty, "The open sheet already shows the error")
      #expect(model.canSend)
      model.send()
      await model.waitForSend()
      #expect(model.phase == .sent)
    }

    @Test("A failed send doesn't keep the closed sheet's model in memory")
    func failureReleasesModel() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      weak var released: PostShareModel?
      do {
        let model = recorder.makeModel()
        released = model
        model.toggle(target(.bluesky(conversationID: "a")))
        model.send()
        await model.waitForSend()
      }
      // The finished send lets go of the model a moment after it reports back.
      for _ in 0..<100 where released != nil { await Task.yield() }
      #expect(released == nil)
    }

    @Test("A failure that lands as the sheet closes is said again")
    func failureWhileClosing() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      let model = recorder.makeModel()
      model.toggle(target(.bluesky(conversationID: "a")))
      model.send()
      await model.waitForSend()
      #expect(recorder.announcements.isEmpty)
      model.sheetClosed()
      model.sheetClosed()
      #expect(recorder.announcements.count == 1)
      #expect(recorder.sentRoutes.isEmpty)
    }

    @Test("Someone new gets one chat, looked up only on Send")
    func newPerson() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      let model = recorder.makeModel()
      model.toggle(target(.person(did: "did:plc:maya")))
      #expect(recorder.resolved.isEmpty)
      for _ in 0..<2 {
        model.send()
        await model.waitForSend()
      }
      #expect(recorder.resolved == ["did:plc:maya"])
      #expect(recorder.bluesky.map(\.chat) == ["new-chat", "new-chat"])
      #expect(recorder.sentRoutes == [.bluesky(conversationID: "new-chat")])
    }

    @Test("Nothing is attempted offline")
    func offline() async {
      let recorder = Recorder()
      recorder.isOnline = false
      let model = recorder.makeModel()
      model.toggle(target(.encrypted(conversationID: "a")))
      model.send()
      await model.waitForSend()
      #expect(recorder.encrypted.isEmpty)
      guard case .failed(let message) = model.phase else {
        Issue.record("Expected a failure")
        return
      }
      #expect(message.contains("offline"))
    }

    @Test("Nothing is sent after the account or window changed")
    func accountChanged() async {
      let recorder = Recorder()
      let model = recorder.makeModel()
      model.toggle(target(.bluesky(conversationID: "a")))
      recorder.isOriginValid = false
      model.send()
      await model.waitForSend()
      #expect(recorder.bluesky.isEmpty)
      #expect(recorder.announcements.isEmpty)
      #expect(model.phase != .sent)
    }

    @Test("A person's chat isn't written to if the account changed while it was looked up")
    func accountChangedDuringLookup() async {
      let recorder = Recorder()
      var services = PostShareModel.Services(
        isOriginValid: { recorder.isOriginValid }, isOnline: { true },
        sendBluesky: { chat, note in recorder.bluesky.append((chat, note)) },
        encryptedBody: { $0 }, sendEncrypted: { _, _, _ in }, resolvePerson: { _ in "" },
        failureMessage: { _ in "Not sent." }, announce: { recorder.announcements.append($0) })
      services.resolvePerson = { _ in
        recorder.isOriginValid = false
        return "new-chat"
      }
      let model = PostShareModel(services: services)
      model.toggle(target(.person(did: "did:plc:maya")))
      model.send()
      await model.waitForSend()
      #expect(recorder.bluesky.isEmpty)
      #expect(recorder.announcements.isEmpty)
    }

    @Test("Closing the sheet mid-send keeps sending and reports a failure with a way to retry")
    func closedMidSend() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      let model = recorder.makeModel()
      recorder.onSend = { model.sheetClosed() }
      model.toggle(target(.bluesky(conversationID: "a")))
      model.send()
      await model.waitForSend()
      guard case .failed(_, _, let retry)? = recorder.announcements.first else {
        Issue.record("Expected a failure announcement")
        return
      }
      retry()
      await model.waitForSend()
      #expect(model.phase == .sent)
      #expect(recorder.sentRoutes == [.bluesky(conversationID: "a")])
    }

    @Test("A message over the limit can't be sent")
    func lengthLimit() {
      let model = Recorder().makeModel()
      model.toggle(target(.bluesky(conversationID: "a")))
      model.note = String(repeating: "a", count: PostShareModel.maxNoteLength)
      #expect(model.canSend)
      model.note += "bc"
      #expect(model.excessCharacters == 2)
      #expect(!model.canSend)
    }
  }

  // MARK: - Encrypted retries

  extension PostShareModelTests {
    @Test("Retrying an encrypted send reuses its message ID unless the message changed")
    func encryptedRetryIdentity() async {
      let recorder = Recorder()
      recorder.failuresLeft = 2
      let model = recorder.makeModel()
      model.toggle(target(.encrypted(conversationID: "a")))
      model.note = "first"
      for _ in 0..<2 {
        model.send()
        await model.waitForSend()
      }
      model.note = "second"
      model.send()
      await model.waitForSend()
      let ids = recorder.messageIDs
      #expect(ids.count == 3)
      #expect(ids[0] == ids[1])
      #expect(ids[1] != ids[2])
      #expect(ids.allSatisfy { UUID(uuidString: $0) != nil && $0 == $0.lowercased() })
    }

    @Test("A failed encrypted send keeps its message ID in a new sheet, until it goes through")
    func encryptedRetryFromNewSheet() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      for _ in 0..<3 {
        let model = recorder.makeModel()
        model.toggle(target(.encrypted(conversationID: "a")))
        model.send()
        await model.waitForSend()
      }
      let ids = recorder.messageIDs
      #expect(ids.count == 3)
      #expect(ids[0] == ids[1], "The first try may have arrived, so the second must not add another message")
      #expect(ids[1] != ids[2], "Sharing again after it went through is a new message")
      #expect(recorder.refreshed == ["a"], "Only a retry catches the chat up first")
    }

    @Test("A retry repeats the first try exactly, even when the post's counts have changed")
    func encryptedRetryKeepsItsBody() async {
      let recorder = Recorder()
      recorder.failuresLeft = 1
      for likes in 1...3 {
        recorder.likes = likes
        let model = recorder.makeModel()
        model.toggle(target(.encrypted(conversationID: "a")))
        model.note = "look"
        model.send()
        await model.waitForSend()
      }
      #expect(recorder.bodies == ["look 1 likes", "look 1 likes", "look 3 likes"])
      #expect(recorder.messageIDs[0] == recorder.messageIDs[1])
    }

    @Test("An old failed send is forgotten, so sharing again later sends a new message")
    func encryptedAttemptExpires() async {
      let recorder = Recorder()
      let start = ContinuousClock.now
      var elapsed = Duration.zero
      recorder.attempts = EncryptedShareAttempts(now: { start + elapsed })
      recorder.failuresLeft = 2
      let waits: [Duration] = [.zero, .seconds(599), .seconds(600)]
      for wait in waits {
        elapsed = wait
        let model = recorder.makeModel()
        model.toggle(target(.encrypted(conversationID: "a")))
        model.send()
        await model.waitForSend()
      }
      let ids = recorder.messageIDs
      #expect(ids.count == 3)
      #expect(ids[0] == ids[1])
      #expect(ids[1] != ids[2])
    }
  }
#endif
