//
//  MessagesSchemaAppLockTests.swift
//  CatbirdTests
//
//  App Lock applies to encrypted chat in Siri and Shortcuts: while the app is locked, every
//  Messages-schema intent and entity query stops before the chat service is opened.
//
//  The types under test are @available(iOS 27.0, *), and Swift Testing's macros reject
//  @available annotations, so each test guards at runtime instead.
//

import AppIntents
import CatbirdMLSCore
import Foundation
import Testing
import os

@testable import Catbird

#if os(iOS) && canImport(GeoToolbox) && compiler(>=6.4)
  @Suite("Messages schema App Lock")
  struct MessagesSchemaAppLockTests {
    /// Thrown in place of opening the chat service, so reaching it is observable.
    private struct ChatServiceOpened: Error {}

    private static let selfDID = "did:plc:self00000000000000000000"

    @available(iOS 27.0, *)
    private struct Request: Sendable {
      let name: String
      let run: @Sendable () async throws -> Void
    }

    @available(iOS 27.0, *)
    private static var person: CatbirdMessagesPersonEntity {
      CatbirdMessagesPersonEntity(id: "did:plc:alex00000000000000000000", displayName: "Alex Rivera")
    }

    @available(iOS 27.0, *)
    private static var message: CatbirdMessagesMessageEntity {
      CatbirdMessagesMessageEntity(
        id: "message-1",
        messageType: .text,
        author: person,
        isRead: false,
        attributes: [],
        conversation: CatbirdMessagesConversationEntity(
          id: "550e8400-e29b-41d4-a716-446655440000",
          recipients: [person],
          displayName: "Alex Rivera",
          previewText: AttributedString("MLS Chat"),
          conversationName: nil,
          isRead: false,
          attributes: [],
          dateLastActive: nil
        ),
        date: Date(timeIntervalSince1970: 1_780_000_000),
        subject: nil,
        body: AttributedString("Hello"),
        attachments: [],
        audioMessage: nil,
        customAttachments: [],
        locations: [],
        links: [],
        messageEffect: nil,
        reaction: nil,
        referencedMessage: nil,
        notificationIdentifier: nil
      )
    }

    @available(iOS 27.0, *)
    private static let queries: [Request] = [
      Request(name: "conversations by id") {
        _ = try await CatbirdMessagesConversationQuery().entities(for: ["conversation-1"])
      },
      Request(name: "conversations matching") {
        _ = try await CatbirdMessagesConversationQuery().entities(matching: "Alex")
      },
      Request(name: "suggested conversations") {
        _ = try await CatbirdMessagesConversationQuery().suggestedEntities()
      },
      Request(name: "messages by id") {
        _ = try await CatbirdMessagesMessageQuery().entities(for: ["message-1"])
      },
      Request(name: "messages matching") {
        _ = try await CatbirdMessagesMessageQuery().entities(matching: "Hello")
      },
      Request(name: "suggested messages") {
        _ = try await CatbirdMessagesMessageQuery().suggestedEntities()
      },
      Request(name: "people by id") {
        _ = try await CatbirdMessagesPersonQuery().entities(for: [selfDID])
      },
      Request(name: "people matching") {
        _ = try await CatbirdMessagesPersonQuery().entities(matching: "Alex")
      },
      Request(name: "suggested people") {
        _ = try await CatbirdMessagesPersonQuery().suggestedEntities()
      }
    ]

    @available(iOS 27.0, *)
    private static let intents: [Request] = [
      Request(name: "draft") {
        let intent = CatbirdDraftMessageSchemaIntent()
        intent.content = AttributedString("Hello")
        _ = try await intent.perform()
      },
      Request(name: "send") {
        let intent = CatbirdSendMessageSchemaIntent()
        intent.destination = .recipient(person)
        intent.content = AttributedString("Hello")
        _ = try await intent.perform()
      },
      Request(name: "edit") {
        let intent = CatbirdEditSentMessageSchemaIntent()
        intent.message = message
        intent.content = AttributedString("Hello again")
        _ = try await intent.perform()
      },
      Request(name: "unsend") {
        let intent = CatbirdUnsendMessageSchemaIntent()
        intent.message = message
        _ = try await intent.perform()
      },
      Request(name: "set read status") {
        let intent = CatbirdSetMessageReadStatusSchemaIntent()
        intent.message = message
        intent.isRead = true
        _ = try await intent.perform()
      }
    ]

    /// Runs `request` through the real App Lock check with a private preference, and reports what
    /// it threw and how often it tried to open the chat service.
    @available(iOS 27.0, *)
    private func outcome(
      of request: Request, appLockEnabled: Bool, unlockSucceeds: Bool = false
    ) async throws -> (error: (any Error)?, opens: Int) {
      let suiteName = "test.app-intents.schema-lock.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }
      defaults.set(Self.selfDID, forKey: IntentAccountResolver.activeAccountDIDKey)

      let preference = AppLockPreferenceStore(
        keychain: FakeAppLockKeychain(),
        accessGroup: "test.blue.catbird.shared",
        legacyDefaults: defaults
      )
      preference.setEnabled(appLockEnabled)

      let opens = OSAllocatedUnfairLock(initialState: 0)
      let access = MessagesSchemaRuntime.Access(
        requireUnlocked: {
          try await AppLockIntentGuard.requireUnlockedForEncryptedChat(
            preferenceStore: preference,
            isCoordinatorUnlocked: { false },
            authenticate: { unlockSucceeds }
          )
        },
        openCoordinator: {
          opens.withLock { $0 += 1 }
          throw ChatServiceOpened()
        }
      )

      var thrown: (any Error)?
      do {
        try await IntentAccountResolver.$store.withValue(defaults) {
          try await MessagesSchemaRuntime.$access.withValue(access) {
            try await request.run()
          }
        }
      } catch {
        thrown = error
      }
      return (thrown, opens.withLock { $0 })
    }

    @Test("While the app is locked, no query or intent opens encrypted chat")
    func lockedStopsEveryRequest() async throws {
      guard #available(iOS 27.0, *) else { return }
      for request in Self.queries + Self.intents {
        let result = try await outcome(of: request, appLockEnabled: true)
        #expect(result.opens == 0, "\(request.name) opened the chat service while locked")
        guard case .encryptedChatLocked? = result.error as? IntentError else {
          Issue.record("\(request.name) threw \(String(describing: result.error)) while locked")
          continue
        }
      }
    }

    @Test("With App Lock off, every query and intent goes on to encrypted chat")
    func unlockedPreferenceProceeds() async throws {
      guard #available(iOS 27.0, *) else { return }
      for request in Self.queries + Self.intents {
        let result = try await outcome(of: request, appLockEnabled: false)
        #expect(result.opens == 1, "\(request.name) did not reach the chat service")
        #expect(result.error is ChatServiceOpened, "\(request.name) threw \(String(describing: result.error))")
      }
    }

    @Test("Unlocking when asked lets every query and intent continue")
    func successfulUnlockProceeds() async throws {
      guard #available(iOS 27.0, *) else { return }
      for request in Self.queries + Self.intents {
        let result = try await outcome(of: request, appLockEnabled: true, unlockSucceeds: true)
        #expect(result.opens == 1, "\(request.name) did not reach the chat service")
        #expect(result.error is ChatServiceOpened, "\(request.name) threw \(String(describing: result.error))")
      }
    }

    @Test("The locked message names encrypted chats")
    func lockedMessageNamesEncryptedChats() {
      let text = String(localized: IntentError.encryptedChatLocked.localizedStringResource)
      #expect(text.contains("encrypted chats"))
      #expect(!text.contains("direct messages"))
    }
  }
#endif
