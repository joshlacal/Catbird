import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// The people someone can start a conversation with, when the server has no answer: neither for who
/// they follow nor for a search.
@MainActor
@Suite("Contact list", .serialized, .timeLimit(.minutes(1)))
struct ContactSearchListTests {
  @Test("a failed load offers another try and never says that you follow nobody")
  func failedLoad() async throws {
    try await withContactList { screen in
      try await screen.wait(for: "Try Again")
      #expect(!screen.said.contains { $0.contains("No Follows") })
    }
  }

  @Test("a failed search says so and offers another try")
  func failedSearch() async throws {
    try await withContactList { screen in
      try screen.type("wren")
      try await screen.wait(for: "Search Failed")
      #expect(screen.labels.contains("Try Again"))
    }
  }

  @Test("a search after a failed one doesn’t bring back older matches")
  func searchAfterFailure() async throws {
    let path = "/xrpc/app.bsky.actor.searchActorsTypeahead"
    let server = ProfileSectionStubProtocol.makeServer()
    server.answer(
      path, with: #"{"actors":[{"did":"did:plc:wren","handle":"wren.test","displayName":"Carolina Wren"}]}"#)
    try await withSpokenScreen(showing: contactList, server: server) { screen in
      try screen.type("ca")
      try await screen.wait(for: "Carolina Wren")
      server.answer(path, with: nil)
      try screen.type("car")
      try await screen.wait(for: "Search Failed")
      try screen.type("caro")
      try await screen.wait(until: { !$0.contains("Search Failed") })
      #expect(!screen.labels.contains { $0.contains("Carolina Wren") })
    }
  }

  @Test("one letter is not looked up, so it finds nobody missing")
  func oneLetter() async throws {
    try await withContactList { screen in
      try screen.type("w")
      try await screen.look(for: .milliseconds(500))
      #expect(!screen.said.contains { $0.contains("No results") || $0.contains("No Results") })
      // The letter did arrive: the next one starts a search.
      try screen.type("wr")
      try await screen.wait(for: "Search Failed")
    }
  }

  @Test("someone who would join through a link shows whether they are picked", arguments: [false, true])
  func pickedWithoutEncryptedChat(isPicked: Bool) async throws {
    let person = MLSParticipantViewModel(
      id: "did:plc:wren", handle: "wren.test", displayName: "Wren", avatarURL: nil)
    let row = ParticipantRow(
      participant: person, isSelected: isPicked, isMLSAvailable: false, unavailableLabel: "Invite via link"
    ) {}
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    try await withSpokenScreen(showing: row, client: client) { screen in
      let button = AppAccessibility.elements(in: screen.page).first { $0.label?.contains("Wren") == true }
      let traits = try #require(button?.traits)
      #expect(traits.contains(.selected) == isPicked)
    }
  }

  private var contactList: ContactSearchList {
    ContactSearchList(
      selectionMode: .single, showMLSStatus: false,
      selectedDIDs: .constant([]), selectionOrder: .constant([]), selectedProfiles: .constant([:]))
  }

  private func withContactList(_ check: (SpokenScreen) async throws -> Void) async throws {
    try await withSpokenScreenAndNoAnswers(showing: contactList, check)
  }
}
