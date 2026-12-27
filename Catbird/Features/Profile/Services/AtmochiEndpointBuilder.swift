import Foundation
import Petrel

// MARK: - Hardened Unauthenticated Endpoint & Policy Builder

enum AtmochiEndpointBuilder {
  private static let forbiddenHeaderNames: Set<String> = [
    "authorization",
    "cookie",
    "set-cookie",
    "proxy-authorization",
    "dpop",
    "x-api-key"
  ]

  /// Strips all credential, cookie, or auth headers so public PDS and CDN redirect hops never
  /// leak viewer tokens or session state.
  static func sanitizedPublicHeaders(_ headers: [String: String]) -> [String: String] {
    var sanitized: [String: String] = [:]
    for (rawName, value) in headers {
      let normalized = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !normalized.isEmpty,
        !forbiddenHeaderNames.contains(normalized),
        !normalized.hasPrefix("x-auth"),
        !normalized.hasPrefix("sec-")
      else {
        continue
      }
      sanitized[rawName] = value
    }
    return sanitized
  }

  static func recordFetchPolicy(
    maxRecordBytes: Int,
    extraHeaders: [String: String] = [:]
  ) -> HardenedFetchPolicy {
    let merged = extraHeaders.merging(["Accept": "application/json"]) { _, new in new }
    return HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: 2,
      maximumBytes: maxRecordBytes,
      oversizeBehavior: .fail,
      acceptedMIMETypes: ["application/json"],
      totalTimeout: 10,
      headers: sanitizedPublicHeaders(merged)
    )
  }

  static func blobFetchPolicy(
    maxSpritePNGBytes: Int,
    extraHeaders: [String: String] = [:]
  ) -> HardenedFetchPolicy {
    let merged = extraHeaders.merging(["Accept": "image/png"]) { _, new in new }
    let cappedBytes = min(maxSpritePNGBytes, AtmochiConstants.lexiconMaxBlobBytes)
    return HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: 3,
      maximumBytes: cappedBytes,
      oversizeBehavior: .fail,
      acceptedMIMETypes: ["image/png", "application/octet-stream"],
      totalTimeout: 12,
      headers: sanitizedPublicHeaders(merged)
    )
  }

  static func getRecordURL(pdsURL: URL, ownerDID: String) throws -> URL {
    guard (try? DID(didString: ownerDID)) != nil else {
      throw AtmochiValidationError.invalidOwnerDID
    }
    guard var components = validatedHTTPSBaseComponents(for: pdsURL) else {
      throw AtmochiValidationError.unsafePDSURL
    }
    components.path = trimmedBasePath(components.path) + "/xrpc/com.atproto.repo.getRecord"
    components.queryItems = [
      URLQueryItem(name: "repo", value: ownerDID),
      URLQueryItem(name: "collection", value: AtmochiConstants.collectionNSID),
      URLQueryItem(name: "rkey", value: AtmochiConstants.recordKey)
    ]
    components.fragment = nil
    guard let url = components.url else { throw AtmochiValidationError.unsafePDSURL }
    return url
  }

  static func getBlobURL(pdsURL: URL, ownerDID: String, cid: String) throws -> URL {
    guard (try? DID(didString: ownerDID)) != nil else {
      throw AtmochiValidationError.invalidOwnerDID
    }
    guard (try? CID.parse(cid)) != nil else {
      throw AtmochiValidationError.invalidSpriteCID
    }
    guard var components = validatedHTTPSBaseComponents(for: pdsURL) else {
      throw AtmochiValidationError.unsafePDSURL
    }
    components.path = trimmedBasePath(components.path) + "/xrpc/com.atproto.sync.getBlob"
    components.queryItems = [
      URLQueryItem(name: "did", value: ownerDID),
      URLQueryItem(name: "cid", value: cid)
    ]
    components.fragment = nil
    guard let url = components.url else { throw AtmochiValidationError.unsafePDSURL }
    return url
  }

  static func validatedHTTPSBaseComponents(for url: URL) -> URLComponents? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty,
      components.user == nil,
      components.password == nil
    else {
      return nil
    }
    var clean = URLComponents()
    clean.scheme = "https"
    clean.host = host
    clean.port = components.port
    clean.path = components.path
    return clean
  }

  static func mapBlobFetchError(_ fetchError: HardenedFetchError) -> any Error {
    switch fetchError {
    case .tooLarge(let limit):
      return AtmochiValidationError.oversizedSpriteBlob(size: limit + 1, limit: limit)
    case .rejected, .tooManyRedirects:
      return AtmochiValidationError.unsafePDSURL
    case .unsupportedContent(let mime):
      return AtmochiValidationError.unsupportedSpriteMIMEType(mime)
    case .httpStatus(400), .httpStatus(404):
      return AtmochiValidationError.corruptPNGData
    case .httpStatus, .timedOut, .network:
      return fetchError
    }
  }

  private static func trimmedBasePath(_ path: String) -> String {
    var base = path
    while base.hasSuffix("/") { base.removeLast() }
    return base
  }
}
