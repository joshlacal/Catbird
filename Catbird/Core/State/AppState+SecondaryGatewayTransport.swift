import CatbirdMLS
import CatbirdMLSCore
import CatbirdNetGuard
import Foundation

extension AppState {
  struct SecondaryAccountGatewayContext: Sendable {
    let bearerToken: String
    let gatewayOrigin: URL
    let homeDsEndpoint: URL
    let homeDsDid: String
    let deviceId: String
  }

  private static let secondaryGatewayMaxResponseBytes = 2 * 1_024 * 1_024
  private static let secondaryGatewayTimeoutSeconds: TimeInterval = 2.7

  nonisolated static func makeSecondaryAccountGatewayTransport(
    context: SecondaryAccountGatewayContext,
    boundedSessionFactory: (@Sendable () -> NetGuardBoundedSession)? = nil
  ) -> PetrelPlatformTransport {
    let strippedHomeDid = context.homeDsDid.split(separator: "#").first.map(String.init) ?? context.homeDsDid
    let exemptHosts = NetGuardFirstPartyExemption.hosts(forFirstPartyOrigin: context.gatewayOrigin)
      .union(NetGuardFirstPartyExemption.hosts(forFirstPartyOrigin: context.homeDsEndpoint))
    let requestPolicy = NetGuardHTTPRequestPolicy(
      maximumBytes: secondaryGatewayMaxResponseBytes,
      oversizeBehavior: .fail,
      redirectPolicy: .stopAndReturnResponse,
      requireSuccessStatus: false,
      totalTimeout: secondaryGatewayTimeoutSeconds,
      exemptHosts: exemptHosts
    )

    return PetrelPlatformTransport(
      atProtoClient: nil,
      homeDsEndpoint: context.homeDsEndpoint,
      homeDsDid: strippedHomeDid,
      ownPdsEndpoint: context.gatewayOrigin,
      actorDeviceId: context.deviceId,
      httpOverride: { request in
        try executeSecondaryGatewayRequest(
          request,
          context: context,
          strippedHomeDid: strippedHomeDid,
          policy: requestPolicy,
          boundedSessionFactory: boundedSessionFactory
        )
      }
    )
  }

  private nonisolated static func executeSecondaryGatewayRequest(
    _ request: PlatformHttpRequest,
    context: SecondaryAccountGatewayContext,
    strippedHomeDid: String,
    policy: NetGuardHTTPRequestPolicy,
    boundedSessionFactory: (@Sendable () -> NetGuardBoundedSession)?
  ) throws -> PlatformHttpResponse {
    guard let url = URL(string: request.url),
      url.scheme?.lowercased() == "https",
      let host = url.host?.lowercased(),
      host == context.gatewayOrigin.host?.lowercased() || host == context.homeDsEndpoint.host?.lowercased()
    else {
      throw CatbirdMLS.MlsError.InvalidInput(message: "Disallowed secondary retirement URL")
    }
    let nsid = url.path.hasPrefix("/xrpc/") ? String(url.path.dropFirst("/xrpc/".count)) : ""
    guard nsid.hasPrefix("blue.catbird.") || nsid.hasPrefix("com.atproto.repo.") else {
      throw CatbirdMLS.MlsError.InvalidInput(message: "Disallowed secondary retirement NSID")
    }

    let boundedSession = makeSecondaryGatewaySession(factory: boundedSessionFactory)
    defer { boundedSession.invalidateAndCancel() }

    var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
    urlRequest.httpMethod = request.method
    urlRequest.httpBody = request.body
    var hasAuth = false
    for header in request.headers {
      if header.name.caseInsensitiveCompare("Authorization") == .orderedSame {
        hasAuth = true
      }
      urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
    }

    if !hasAuth {
      try attachSecondaryGatewayAuth(
        to: &urlRequest,
        context: context,
        nsid: nsid,
        session: boundedSession,
        policy: policy
      )
    }

    let result = try boundedSession.performSync(
      urlRequest,
      policy: policy,
      timeoutSeconds: secondaryGatewayTimeoutSeconds
    )
    let headers = result.response.allHeaderFields.map { rawName, rawValue in
      PlatformHttpHeader(name: String(describing: rawName), value: String(describing: rawValue))
    }
    return PlatformHttpResponse(
      status: UInt16(clamping: result.response.statusCode),
      headers: headers,
      body: result.data
    )
  }

  private nonisolated static func makeSecondaryGatewaySession(
    factory: (@Sendable () -> NetGuardBoundedSession)?
  ) -> NetGuardBoundedSession {
    if let factory {
      return factory()
    }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 2.5
    config.timeoutIntervalForResource = 2.5
    return NetGuardBoundedSession(configuration: config, guards: .system)
  }

  private nonisolated static func attachSecondaryGatewayAuth(
    to urlRequest: inout URLRequest,
    context: SecondaryAccountGatewayContext,
    nsid: String,
    session: NetGuardBoundedSession,
    policy: NetGuardHTTPRequestPolicy
  ) throws {
    guard let url = urlRequest.url else { return }
    if url.host?.caseInsensitiveCompare(context.gatewayOrigin.host ?? "") == .orderedSame {
      urlRequest.setValue("Bearer \(context.bearerToken)", forHTTPHeaderField: "Authorization")
    } else if url.host?.caseInsensitiveCompare(context.homeDsEndpoint.host ?? "") == .orderedSame,
      nsid.hasPrefix("blue.catbird.chat.")
    {
      let strippedHomeDid = context.homeDsDid.split(separator: "#").first.map(String.init) ?? context.homeDsDid
      let serviceJwt = try fetchSecondaryServiceAuthToken(
        context: context,
        strippedHomeDid: strippedHomeDid,
        nsid: nsid,
        session: session,
        policy: policy
      )
      urlRequest.setValue("Bearer \(serviceJwt)", forHTTPHeaderField: "Authorization")
    }
  }

  private nonisolated static func fetchSecondaryServiceAuthToken(
    context: SecondaryAccountGatewayContext,
    strippedHomeDid: String,
    nsid: String,
    session: NetGuardBoundedSession,
    policy: NetGuardHTTPRequestPolicy
  ) throws -> String {
    var components = URLComponents(
      url: context.gatewayOrigin.appendingPathComponent("xrpc/com.atproto.server.getServiceAuth"),
      resolvingAgainstBaseURL: false
    )
    components?.queryItems = [
      URLQueryItem(name: "aud", value: MLSEnvironment.chatAudience(for: strippedHomeDid)),
      URLQueryItem(name: "lxm", value: nsid)
    ]
    guard let authURL = components?.url else {
      throw CatbirdMLS.MlsError.Internal(message: "Invalid secondary getServiceAuth URL")
    }
    var authReq = URLRequest(url: authURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
    authReq.httpMethod = "GET"
    authReq.setValue("Bearer \(context.bearerToken)", forHTTPHeaderField: "Authorization")
    authReq.setValue("application/json", forHTTPHeaderField: "Accept")
    let authResult = try session.performSync(
      authReq,
      policy: policy,
      timeoutSeconds: secondaryGatewayTimeoutSeconds
    )
    guard (200..<300).contains(authResult.response.statusCode),
      let json = try? JSONSerialization.jsonObject(with: authResult.data) as? [String: Any],
      let serviceJwt = json["token"] as? String,
      !serviceJwt.isEmpty
    else {
      throw CatbirdMLS.MlsError.Internal(
        message: "Secondary getServiceAuth(\(nsid)) failed closed with HTTP \(authResult.response.statusCode)"
      )
    }
    return serviceJwt
  }
}
