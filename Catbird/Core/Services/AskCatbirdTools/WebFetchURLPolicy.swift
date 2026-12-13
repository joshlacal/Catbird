import CatbirdNetGuard
import Foundation

/// Decides which web addresses Ask Catbird may open.
///
/// The reader only performs anonymous GET requests to public hosts on default ports.
/// Hosts that name the device, the local network or private address space are
/// rejected both by name and by every resolved address, and each redirect is
/// checked again before it is followed.
enum WebFetchURLPolicy {
  enum Rejection: Error, Equatable, LocalizedError {
    case invalidURL
    case unsupportedScheme
    case embeddedCredentials
    case nonDefaultPort
    case blockedHost
    case unresolvableHost

    var errorDescription: String? {
      switch self {
      case .invalidURL:
        String(
          localized: "The link is not a valid web address.",
          comment: "Ask Catbird web reader rejection: malformed URL."
        )
      case .unsupportedScheme:
        String(
          localized: "Only http and https links can be read.",
          comment: "Ask Catbird web reader rejection: unsupported URL scheme."
        )
      case .embeddedCredentials:
        String(
          localized: "Links that contain a user name or password cannot be read.",
          comment: "Ask Catbird web reader rejection: URL contains credentials."
        )
      case .nonDefaultPort:
        String(
          localized: "Links that use a custom port cannot be read.",
          comment: "Ask Catbird web reader rejection: URL uses a non-default port."
        )
      case .blockedHost:
        String(
          localized: "Links to this device or a private network cannot be read.",
          comment: "Ask Catbird web reader rejection: private or local host."
        )
      case .unresolvableHost:
        String(
          localized: "The website's address could not be found.",
          comment: "Ask Catbird web reader rejection: DNS lookup failed."
        )
      }
    }
  }

  typealias IPv4Address = NetGuardIPv4Address
  typealias IPv6Address = NetGuardIPv6Address
  typealias ResolvedAddress = NetGuardResolvedAddress
  typealias AddressResolver = NetGuardAsyncResolver
  typealias DNSResolutionCache = NetGuardDNSResolutionCache

  static let maximumURLLength = 2048

  /// Validates the syntax and host name of a link without network access.
  static func validate(_ string: String) throws -> URL {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= maximumURLLength,
      let url = URL(string: trimmed)
    else { throw Rejection.invalidURL }
    return try validate(url)
  }

  static func validate(_ url: URL) throws -> URL {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else { throw Rejection.invalidURL }
    guard scheme == "http" || scheme == "https" else { throw Rejection.unsupportedScheme }
    guard components.user == nil, components.password == nil else {
      throw Rejection.embeddedCredentials
    }
    if let port = components.port, port != (scheme == "https" ? 443 : 80) {
      throw Rejection.nonDefaultPort
    }
    guard let rawHost = components.host, !rawHost.isEmpty else { throw Rejection.invalidURL }
    guard !isBlockedHostName(rawHost) else { throw Rejection.blockedHost }
    return url
  }

  /// Rejects names that address the device or a local network, and literal
  /// addresses in private, loopback, link-local, multicast or reserved space.
  static func isBlockedHostName(_ rawHost: String) -> Bool {
    NetGuardAddressPolicy.isBlockedHostName(rawHost)
  }

  /// Resolves the host and rejects it when any returned address is not public.
  static func validateResolvedAddresses(
    of url: URL,
    resolver: AddressResolver = { try await WebFetchURLPolicy.systemResolve($0) }
  ) async throws {
    guard let host = url.host(percentEncoded: false) else { throw Rejection.invalidURL }
    do {
      try await NetGuardDNSResolver.validateResolvedHost(host, resolver: resolver)
    } catch let error as NetGuardError {
      throw mapNetGuardError(error)
    }
  }

  /// Judges an address string as reported by `URLSessionTaskTransactionMetrics.remoteAddress`
  /// (an IPv4 or IPv6 literal, possibly with a `%zone` suffix). Anything that does not parse
  /// as an address is treated as blocked.
  static func isBlockedAddressString(_ address: String) -> Bool {
    !NetGuardAddressPolicy.isPublicAddressString(address)
  }

  // MARK: - Address classification

  static func isBlocked(_ address: ResolvedAddress) -> Bool {
    !NetGuardAddressPolicy.isPublicAddress(address)
  }

  static func isBlocked(ipv4 address: IPv4Address) -> Bool {
    !NetGuardAddressPolicy.isPublicIPv4(address.bytes)
  }

  static func isBlocked(ipv6 address: IPv6Address) -> Bool {
    !NetGuardAddressPolicy.isPublicIPv6(address.bytes)
  }

  // MARK: - Resolution

  static let sharedDNSCache = NetGuardDNSResolutionCache.shared

  static func systemResolve(_ host: String) async throws -> [ResolvedAddress] {
    try await sharedDNSCache.resolve(host, using: rawSystemResolve)
  }

  static func rawSystemResolve(_ host: String) async throws -> [ResolvedAddress] {
    do {
      return try await NetGuardDNSResolver.systemResolve(host)
    } catch let error as NetGuardError {
      throw mapNetGuardError(error)
    }
  }

  private static func mapNetGuardError(_ error: NetGuardError) -> Rejection {
    switch error {
    case .missingHost:
      return .invalidURL
    case .blockedHost:
      return .blockedHost
    case .unresolvableHost:
      return .unresolvableHost
    }
  }
}
