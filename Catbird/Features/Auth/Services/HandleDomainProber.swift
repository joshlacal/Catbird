import Foundation
import OSLog

/// Resolution state for the single `@handle` entry field on `LoginView`.
public enum HandleResolutionState: Equatable, Sendable {
  case idle
  case defaultBsky(inferredHandle: String)  // e.g., "alice" -> "alice.bsky.social"
  case resolving(domain: String)
  case verifiedCustomPDS(
    handle: String,
    did: String,
    pdsEndpoint: URL,
    signingKeyType: String  // e.g., "ES256K" or "P-256"
  )
  case unverifiedOrFallback(domain: String, reason: String)

  /// Normalized full handle ready for authentication submission.
  public var resolvedHandleForSubmission: String? {
    switch self {
    case .idle:
      return nil
    case .defaultBsky(let inferredHandle):
      return inferredHandle
    case .resolving(let domain):
      return domain
    case .verifiedCustomPDS(let handle, _, _, _):
      return handle
    case .unverifiedOrFallback(let domain, _):
      return domain
    }
  }
}

@MainActor
protocol HandleDomainProbing: Sendable {
  /// Resolves `_atproto.<domain>` TXT or `https://<domain>/.well-known/atproto-did`,
  /// then fetches the DID document to extract `service[#atproto_pds].serviceEndpoint`.
  func probeHandle(_ rawInput: String) async -> HandleResolutionState
}

/// Production custom-domain handle & PDS endpoint prober with bounded timeouts and injectable transport.
@MainActor
final class LiveHandleDomainProber: HandleDomainProbing {
  typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  static let maximumResponseBytes = 256 * 1_024
  static let totalTimeout: TimeInterval = 2.8

  private let loadData: DataLoader
  private let logger = Logger(subsystem: "blue.catbird.app", category: "HandleDomainProber")
  private var cache: [String: HandleResolutionState] = [:]

  init(loadData: DataLoader? = nil) {
    if let loadData {
      self.loadData = loadData
    } else {
      self.loadData = Self.makeHardenedLoader(fetcher: .shared)
    }
  }

  // periphery:ignore - HardenedFetchCallersTests injects a stub fetcher.
  init(fetcher: HardenedURLFetcher) {
    self.loadData = Self.makeHardenedLoader(fetcher: fetcher)
  }

  private nonisolated static func makeHardenedLoader(fetcher: HardenedURLFetcher) -> DataLoader {
    { request in
      guard let url = request.url else {
        throw HardenedFetchError.rejected(.invalidURL)
      }
      let policy = HardenedFetchPolicy(
        allowedSchemes: ["https"],
        maximumRedirects: 0,
        maximumBytes: maximumResponseBytes,
        oversizeBehavior: .fail,
        totalTimeout: totalTimeout,
        headers: request.allHTTPHeaderFields ?? [:]
      )
      let result = try await fetcher.fetch(url, policy: policy)
      return (result.data, result.response)
    }
  }

  /// Pure classification before any network I/O runs.
  nonisolated static func classifyLocalInput(_ rawInput: String) -> LocalClassification {
    let trimmed = rawInput
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "@", with: "")
      .lowercased()

    guard !trimmed.isEmpty else {
      return .empty
    }

    if !trimmed.contains(".") {
      return .bareUsername(inferredHandle: "\(trimmed).bsky.social")
    }

    if trimmed == "bsky.social" || trimmed.hasSuffix(".bsky.social") {
      let prefix = trimmed.replacingOccurrences(of: ".bsky.social", with: "")
      guard !prefix.isEmpty, !prefix.contains(".") else {
        return trimmed.hasSuffix(".") ? .incompleteDomain : .customDomain(trimmed)
      }
      return .defaultBsky(inferredHandle: trimmed)
    }

    let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2,
          labels.allSatisfy({ !$0.isEmpty }),
          let tld = labels.last,
          tld.count >= 2
    else {
      return .incompleteDomain
    }

    return .customDomain(trimmed)
  }

  enum LocalClassification: Equatable, Sendable {
    case empty
    case incompleteDomain
    case bareUsername(inferredHandle: String)
    case defaultBsky(inferredHandle: String)
    case customDomain(String)
  }

  func probeHandle(_ rawInput: String) async -> HandleResolutionState {
    switch Self.classifyLocalInput(rawInput) {
    case .empty, .incompleteDomain:
      return .idle
    case .bareUsername(let inferred), .defaultBsky(let inferred):
      return .defaultBsky(inferredHandle: inferred)
    case .customDomain(let domain):
      if let cached = cache[domain] {
        return cached
      }
      let resolved = await resolveCustomDomain(domain)
      if !Task.isCancelled {
        cache[domain] = resolved
      }
      return resolved
    }
  }

  private func resolveCustomDomain(_ domain: String) async -> HandleResolutionState {
    let loader = self.loadData

    guard let did = await Self.resolveDID(for: domain, loadData: loader), !Task.isCancelled else {
      return .unverifiedOrFallback(
        domain: domain,
        reason: "Custom domain detected; server routing will verify during sign-in."
      )
    }

    guard let docInfo = await Self.fetchDIDDocumentEndpoint(did: did, loadData: loader),
          !Task.isCancelled
    else {
      return .unverifiedOrFallback(
        domain: domain,
        reason: "Handle verified; server routing will finish during sign-in."
      )
    }

    logger.debug("Verified custom domain \(domain, privacy: .private) -> \(docInfo.pdsEndpoint.host() ?? "", privacy: .public)")
    return .verifiedCustomPDS(
      handle: domain,
      did: did,
      pdsEndpoint: docInfo.pdsEndpoint,
      signingKeyType: docInfo.signingKeyType
    )
  }

  // MARK: - Network Steps (Nonisolated Static for Clean Concurrency)

  struct DIDEndpointSummary: Equatable, Sendable {
    let pdsEndpoint: URL
    let signingKeyType: String
  }

  nonisolated private static func resolveDID(
    for domain: String,
    loadData: @escaping DataLoader
  ) async -> String? {
    // 1. Try HTTPS .well-known/atproto-did first (lowest latency for self-hosters)
    if let wellKnownURL = URL(string: "https://\(domain)/.well-known/atproto-did") {
      var request = URLRequest(url: wellKnownURL)
      request.setValue("text/plain", forHTTPHeaderField: "Accept")
      if let (data, response) = try? await loadData(request),
         let http = response as? HTTPURLResponse,
         (200..<300).contains(http.statusCode),
         let text = String(data: data, encoding: .utf8)?
           .trimmingCharacters(in: .whitespacesAndNewlines),
         text.hasPrefix("did:") {
        return text
      }
    }

    if Task.isCancelled { return nil }

    // 2. Fallback to DNS-over-HTTPS TXT lookup for _atproto.<domain>
    if var components = URLComponents(string: "https://cloudflare-dns.com/dns-query") {
      components.queryItems = [
        URLQueryItem(name: "name", value: "_atproto.\(domain)"),
        URLQueryItem(name: "type", value: "TXT")
      ]
      if let dohURL = components.url {
        var request = URLRequest(url: dohURL)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        if let (data, response) = try? await loadData(request),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let did = parseDoHTXTRecord(from: data) {
          return did
        }
      }
    }

    return nil
  }

  nonisolated static func parseDoHTXTRecord(from data: Data) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let answers = json["Answer"] as? [[String: Any]]
    else {
      return nil
    }
    for answer in answers {
      guard let rawData = answer["data"] as? String else { continue }
      let unquoted = rawData
        .trimmingCharacters(in: CharacterSet(charactersIn: "\" \t\r\n"))
      if let range = unquoted.range(of: "did=") {
        let candidate = String(unquoted[range.upperBound...])
          .trimmingCharacters(in: CharacterSet(charactersIn: "\" \t\r\n"))
        if candidate.hasPrefix("did:") {
          return candidate
        }
      }
    }
    return nil
  }

  nonisolated private static func fetchDIDDocumentEndpoint(
    did: String,
    loadData: @escaping DataLoader
  ) async -> DIDEndpointSummary? {
    let docURL: URL?
    if did.hasPrefix("did:plc:") {
      docURL = URL(string: "https://plc.directory/\(did)")
    } else if did.hasPrefix("did:web:") {
      let hostPart = String(did.dropFirst("did:web:".count))
        .replacingOccurrences(of: "%3A", with: ":")
      docURL = URL(string: "https://\(hostPart)/.well-known/did.json")
    } else {
      docURL = nil
    }

    guard let url = docURL else { return nil }
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    guard let (data, response) = try? await loadData(request),
          let http = response as? HTTPURLResponse,
          (200..<300).contains(http.statusCode)
    else {
      return nil
    }

    return parseDIDDocument(data: data)
  }

  nonisolated static func parseDIDDocument(data: Data) -> DIDEndpointSummary? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let services = json["service"] as? [[String: Any]]
    else {
      return nil
    }

    var foundEndpoint: URL?
    for svc in services {
      let id = (svc["id"] as? String) ?? ""
      let type = (svc["type"] as? String) ?? ""
      if id == "#atproto_pds" || id.hasSuffix("#atproto_pds") || type == "AtprotoPersonalDataServer",
         let endpointStr = svc["serviceEndpoint"] as? String,
         let url = URL(string: endpointStr),
        url.scheme?.lowercased() == "https",
        url.host != nil
      {
        foundEndpoint = url
        break
      }
    }

    guard let pdsEndpoint = foundEndpoint else { return nil }

    var keyType = "ES256K"
    if let methods = json["verificationMethod"] as? [[String: Any]] {
      for method in methods {
        let id = (method["id"] as? String) ?? ""
        guard id == "#atproto" || id.hasSuffix("#atproto") || methods.count == 1 else { continue }
        let vmType = (method["type"] as? String) ?? ""
        let multibase = (method["publicKeyMultibase"] as? String) ?? ""
        if multibase.hasPrefix("zDna") || vmType.contains("Secp256r1") || vmType.contains("P-256") {
          keyType = "P-256"
        } else if multibase.hasPrefix("zQ3sh") || vmType.contains("Secp256k1") {
          keyType = "ES256K"
        }
        break
      }
    }

    return DIDEndpointSummary(pdsEndpoint: pdsEndpoint, signingKeyType: keyType)
  }
}
