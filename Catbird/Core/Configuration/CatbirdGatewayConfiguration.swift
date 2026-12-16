import Foundation
#if DEBUG
@_spi(Fixtures) import Petrel
#else
import Petrel
#endif

enum CatbirdGatewayConfigurationError: Error, Equatable {
  case e2eModeRequired
  case invalidOverride
}

/// The single routing decision for foreground Catbird traffic that terminates at Nest or MLS.
///
/// Production is immutable. The staging deployment can be selected only by the exact launch
/// argument emitted by the E2E harness while `--e2e-mode` is also present. DEBUG builds given an
/// explicit runtime fixture config (`CATBIRD_RUNTIME_FIXTURE_CONFIG` or
/// `--catbird-runtime-fixture-config`) route to that local gateway only; an invalid config refuses
/// to launch rather than falling back to a real deployment.
struct CatbirdGatewayConfiguration: Sendable, Equatable {
  private enum Deployment: Sendable, Equatable {
    case production
    case stagingE2E
    #if DEBUG
    case runtimeFixture(URL)
    #endif
  }

  private static let overrideArgument = "--catbird-gateway-origin"
  private static let overridePrefix = "\(overrideArgument)="
  private static let e2eModeArgument = "--e2e-mode"

  private static let productionOrigin = URL(string: "https://api.catbird.blue")!
  private static let stagingOrigin = URL(string: "https://dev-api.catbird.blue")!

  private let deployment: Deployment

  static let current: Self = {
    #if DEBUG && canImport(Network) && canImport(Security)
    // Activation installs the fixture tunnel before any Petrel client reads this origin.
    let fixtureOrigin: URL?
    do {
      fixtureOrigin = try DebugGatewayTransport.shared.activate()
        ? DebugGatewayTransport.shared.activeManifest?.origin : nil
    } catch {
      preconditionFailure("Invalid Catbird runtime fixture configuration: \(error)")
    }
    if let fixtureOrigin {
      guard !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix(overrideArgument) }) else {
        preconditionFailure("Runtime fixture and staging gateway override are mutually exclusive")
      }
      return Self(deployment: .runtimeFixture(fixtureOrigin))
    }
    #endif
    do {
      return try resolve(arguments: ProcessInfo.processInfo.arguments)
    } catch {
      preconditionFailure("Invalid Catbird E2E gateway configuration")
    }
  }()

  var isRuntimeFixture: Bool {
    #if DEBUG
    if case .runtimeFixture = deployment { return true }
    #endif
    return false
  }

  var origin: URL {
    switch deployment {
    case .production:
      Self.productionOrigin
    case .stagingE2E:
      Self.stagingOrigin
    #if DEBUG
    case .runtimeFixture(let origin):
      origin
    #endif
    }
  }

  /// Nest's service DID, used for gateway-owned foreground XRPC endpoints.
  var serviceDID: String {
    switch deployment {
    case .production:
      "did:web:api.catbird.blue"
    case .stagingE2E:
      "did:web:dev-api.catbird.blue"
    #if DEBUG
    case .runtimeFixture(let origin):
      "did:web:\(origin.host ?? "")"
    #endif
    }
  }

  /// Catbird Intelligence AppView service reference (`<did>#<service_id>`).
  /// Nest validates `atproto-proxy` requires a `#service_id` matching `catbird_intel`.
  var intelServiceDID: String {
    "did:web:intel.catbird.blue#catbird_intel"
  }

  /// MLS uses a distinct DID from Nest and must never inherit the Nest service DID.
  var mlsServiceDID: String? {
    switch deployment {
    case .production:
      nil
    case .stagingE2E:
      "did:web:dev-api.catbird.blue:mls#atproto_mls"
    #if DEBUG
    case .runtimeFixture(let origin):
      "did:web:\(origin.host ?? ""):mls#atproto_mls"
    #endif
    }
  }

  func mlsServiceDID(for accountDID: String) -> String? {
    #if DEBUG && canImport(Network) && canImport(Security)
    if let fixture = DebugFixtureTransport.current,
       let account = fixture.accounts.first(where: { $0.did == accountDID }),
       let gateway = fixture.origin.host, gateway.hasPrefix("gateway-") {
      let service = account.label == "alice" ? "ds1" : "ds2"
      let host = "\(service)-\(gateway.dropFirst("gateway-".count))"
      if let endpoint = URL(string: "https://\(host)"), fixture.permits(endpoint) {
        return "did:web:\(host)#atproto_mls"
      }
    }
    #endif
    return mlsServiceDID
  }

  static func resolve(arguments: [String]) throws -> Self {
    let overrideArguments = arguments.filter { $0.hasPrefix(overrideArgument) }
    guard overrideArguments.count <= 1 else {
      throw CatbirdGatewayConfigurationError.invalidOverride
    }

    guard let overrideArgument = overrideArguments.first else {
      return Self(deployment: .production)
    }
    guard overrideArgument.hasPrefix(overridePrefix) else {
      throw CatbirdGatewayConfigurationError.invalidOverride
    }
    guard arguments.contains(e2eModeArgument) else {
      throw CatbirdGatewayConfigurationError.e2eModeRequired
    }

    let rawOrigin = String(overrideArgument.dropFirst(overridePrefix.count))
    guard rawOrigin == stagingOrigin.absoluteString else {
      throw CatbirdGatewayConfigurationError.invalidOverride
    }
    return Self(deployment: .stagingE2E)
  }

  static func petrelGateway(origin: URL) throws -> GatewayConfiguration {
    try GatewayConfiguration(
      gatewayURL: origin,
      callbackURL: URL(string: "https://catbird.blue/oauth/callback")!,
      permissionCallbackURL: URL(string: "https://catbird.blue/oauth/permission-callback")!,
      upgradeScopeReplacements: retiredChatGrants
    )
  }

  /// Nest no longer reissues Labyrinth grants. Only these published legacy grants can
  /// be replaced, and only in an explicit consent flow for their Partridge successors.
  static let retiredChatGrants: [String: String] = {
    // Freeze the two historical Space types even if the current collection lists evolve.
    let oldMailbox =
      "space:blue.catbird.labyrinth.mailbox?action=create&action=delete&action=read&action=update&collection=blue.catbird.labyrinth.attachmentManifest&collection=blue.catbird.labyrinth.circleOwnerState&collection=blue.catbird.labyrinth.device&collection=blue.catbird.labyrinth.epoch&collection=blue.catbird.labyrinth.epochMember&collection=blue.catbird.labyrinth.inviteLinkSecret&collection=blue.catbird.labyrinth.otcSession&collection=blue.catbird.labyrinth.ownerBatch&collection=blue.catbird.labyrinth.readState&collection=blue.catbird.labyrinth.virtualDevice&manage=create&manage=delete"
    let oldConversation =
      "space:blue.catbird.labyrinth.conversation?action=create&action=delete&action=read&action=update&authority=*&collection=blue.catbird.labyrinth.attachmentManifest&collection=blue.catbird.labyrinth.authorRedaction&collection=blue.catbird.labyrinth.batch&collection=blue.catbird.labyrinth.mek"
    let preInviteMailbox = oldMailbox.replacingOccurrences(
      of: "&collection=blue.catbird.labyrinth.inviteLinkSecret", with: ""
    )
    return [
      "repo:blue.catbird.labyrinth.mailboxKeys": "repo:blue.catbird.partridge.mailboxKeys",
      oldMailbox: CatbirdOAuthScopes.partridgeMailboxScope,
      preInviteMailbox: CatbirdOAuthScopes.partridgeMailboxScope,
      oldConversation: CatbirdOAuthScopes.partridgeConversationScope,
    ]
  }()
}

extension CIDString {
  static func != (lhs: CIDString, rhs: CID) -> Bool {
    lhs.string != rhs.string
  }

  static func != (lhs: CID, rhs: CIDString) -> Bool {
    lhs.string != rhs.string
  }
}
