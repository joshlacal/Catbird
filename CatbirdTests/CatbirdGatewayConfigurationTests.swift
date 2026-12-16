import Foundation
import Testing

@testable import Catbird

@Suite("Catbird gateway configuration")
struct CatbirdGatewayConfigurationTests {
  @Test("production is the immutable default")
  func productionDefault() throws {
    let configuration = try CatbirdGatewayConfiguration.resolve(arguments: [])

    #expect(configuration.origin == URL(string: "https://api.catbird.blue")!)
    #expect(configuration.serviceDID == "did:web:api.catbird.blue")

    let e2eWithoutOverride = try CatbirdGatewayConfiguration.resolve(arguments: [
      "Catbird", "--e2e-mode",
    ])
    #expect(e2eWithoutOverride == configuration)
  }

  @Test("consent can replace only the four historical encrypted chat grants")
  func retiredChatGrants() throws {
    let configuration = try CatbirdGatewayConfiguration.resolve(arguments: [])
    let gateway = try CatbirdGatewayConfiguration.petrelGateway(origin: configuration.origin)
    let replacements = gateway.upgradeScopeReplacements
    let mailbox = CatbirdOAuthScopes.partridgeMailboxScope
    let conversation = CatbirdOAuthScopes.partridgeConversationScope
    let legacyMailbox = mailbox.replacingOccurrences(of: "blue.catbird.partridge.", with: "blue.catbird.labyrinth.")
    let legacyConversation = conversation.replacingOccurrences(
      of: "blue.catbird.partridge.", with: "blue.catbird.labyrinth.")
    let firstMailbox = legacyMailbox.replacingOccurrences(
      of: "&collection=blue.catbird.labyrinth.inviteLinkSecret", with: ""
    )
    #expect(replacements.count == 4)
    #expect(replacements["repo:blue.catbird.labyrinth.mailboxKeys"] == "repo:blue.catbird.partridge.mailboxKeys")
    #expect(replacements[legacyMailbox] == mailbox)
    #expect(replacements[firstMailbox] == mailbox)
    #expect(replacements[legacyConversation] == conversation)
  }

  @Test("the exact dev-api origin is available only in E2E mode")
  func exactStagingOverride() throws {
    let configuration = try CatbirdGatewayConfiguration.resolve(arguments: [
      "Catbird",
      "--e2e-mode",
      "--catbird-gateway-origin=https://dev-api.catbird.blue",
    ])

    #expect(configuration.origin == URL(string: "https://dev-api.catbird.blue")!)
    #expect(configuration.serviceDID == "did:web:dev-api.catbird.blue")
  }

  @Test("a staging override without E2E mode fails closed")
  func stagingRequiresE2EMode() {
    #expect(throws: CatbirdGatewayConfigurationError.e2eModeRequired) {
      try CatbirdGatewayConfiguration.resolve(arguments: [
        "Catbird",
        "--catbird-gateway-origin=https://dev-api.catbird.blue",
      ])
    }
  }

  @Test(
    "unapproved and non-canonical gateway origins fail closed",
    arguments: [
      "https://evil.example",
      "http://dev-api.catbird.blue",
      "https://user@dev-api.catbird.blue",
      "https://user:password@dev-api.catbird.blue",
      "https://dev-api.catbird.blue#fragment",
      "https://dev-api.catbird.blue:443",
      "https://dev-api.catbird.blue:444",
      "https://dev-api.catbird.blue.evil.example",
      "https://dev-api.catbird.blue/",
      "https://dev-api.catbird.blue?query=value",
      "https://DEV-API.catbird.blue",
      "https://dev-api.catbird.blue%2eevil.example",
    ]
  )
  func rejectsOriginTricks(origin: String) {
    #expect(throws: CatbirdGatewayConfigurationError.invalidOverride) {
      try CatbirdGatewayConfiguration.resolve(arguments: [
        "Catbird",
        "--e2e-mode",
        "--catbird-gateway-origin=\(origin)",
      ])
    }
  }

  @Test("duplicate selectors fail closed")
  func duplicateSelectors() {
    #expect(throws: CatbirdGatewayConfigurationError.invalidOverride) {
      try CatbirdGatewayConfiguration.resolve(arguments: [
        "Catbird",
        "--e2e-mode",
        "--catbird-gateway-origin=https://dev-api.catbird.blue",
        "--catbird-gateway-origin=https://dev-api.catbird.blue",
      ])
    }
  }

  @Test("malformed selector syntax fails closed")
  func malformedSelectorSyntax() {
    for argument in [
      "--catbird-gateway-origin",
      "--catbird-gateway-origin:https://dev-api.catbird.blue",
      "--catbird-gateway-origin-extra=https://dev-api.catbird.blue",
    ] {
      #expect(throws: CatbirdGatewayConfigurationError.invalidOverride) {
        try CatbirdGatewayConfiguration.resolve(arguments: [
          "Catbird", "--e2e-mode", argument,
        ])
      }
    }
  }

  @Test("foreground gateway call sites use the centralized decision")
  func foregroundWiring() throws {
    let repositoryURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let expectedFragments = [
      "Catbird/Core/State/AuthManager.swift":
        "static let gatewayURL = CatbirdGatewayConfiguration.current.origin",
      "Catbird/Features/Chat/Services/ChatManager.swift":
        "CatbirdGatewayConfiguration.current.serviceDID",
      "Catbird/Features/Chat/Services/ChatHeartbeatManager.swift":
        "CatbirdGatewayConfiguration.current.serviceDID",
      "Catbird/Features/Notifications/Services/NotificationManager.swift":
        "notificationServiceDIDString: String = CatbirdGatewayConfiguration.current.serviceDID",
      "Catbird/AppIntents/Support/IntentClientProvider.swift":
        "petrelGateway(origin: CatbirdGatewayConfiguration.current.origin)",
    ]

    for (path, fragment) in expectedFragments {
      let source = try String(
        contentsOf: repositoryURL.appendingPathComponent(path),
        encoding: .utf8
      )
      // A wrapped argument list still uses the same gateway.
      let call = source.filter { !$0.isWhitespace }
      let expected = fragment.filter { !$0.isWhitespace }
      #expect(call.contains(expected), "Missing centralized routing in \(path)")
    }

  }
}
