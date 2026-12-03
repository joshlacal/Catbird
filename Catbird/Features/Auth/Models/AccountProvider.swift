import Foundation

/// An AT Protocol account provider Catbird offers by name when creating an account.
///
/// Every address below was read from the provider's own server, not inferred from
/// its name: `serviceURL` answers `com.atproto.server.describeServer` and lists
/// `create` under `prompt_values_supported` in `/.well-known/oauth-authorization-server`
/// (so sign-up through OAuth works), and the terms and privacy addresses are the
/// `links` that `describeServer` returns. Community guidelines are not part of that
/// response; each one is the page the provider itself publishes, and is `nil` where
/// the provider has no page of its own to link.
///
/// To add or re-check a provider:
/// `curl https://<host>/xrpc/com.atproto.server.describeServer`
struct AccountProvider: Identifiable, Hashable, Sendable {
  let id: String
  /// The name people know the provider by.
  let name: String
  /// The account server that sign-up starts against.
  let serviceURL: URL
  let termsOfServiceURL: URL
  let privacyPolicyURL: URL
  let communityGuidelinesURL: URL?

  /// The provider's address without the scheme, as shown under its name.
  var displayHost: String { serviceURL.host() ?? serviceURL.absoluteString }
}

extension AccountProvider {
  static let bluesky = AccountProvider(
    id: "bluesky",
    name: "Bluesky",
    serviceURL: address("https://bsky.social"),
    termsOfServiceURL: address("https://bsky.social/about/support/tos"),
    privacyPolicyURL: address("https://bsky.social/about/support/privacy-policy"),
    communityGuidelinesURL: address("https://bsky.social/about/support/community-guidelines")
  )

  static let blacksky = AccountProvider(
    id: "blacksky",
    name: "Blacksky",
    serviceURL: address("https://blacksky.app"),
    termsOfServiceURL: address("https://www.blackskyweb.xyz/about/support/tos"),
    privacyPolicyURL: address("https://www.blackskyweb.xyz/about/support/privacy-policy"),
    communityGuidelinesURL: address("https://docs.blacksky.community/blacksky-community-guidelines")
  )

  /// Eurosky publishes terms and a privacy policy but no community guidelines page
  /// of its own, so none is linked.
  static let eurosky = AccountProvider(
    id: "eurosky",
    name: "Eurosky",
    serviceURL: address("https://eurosky.social"),
    termsOfServiceURL: address("https://eurosky.tech/accounts/terms"),
    privacyPolicyURL: address("https://eurosky.tech/accounts/privacy"),
    communityGuidelinesURL: nil
  )

  /// The providers offered by name, in the order they are shown.
  static let featured: [AccountProvider] = [.bluesky, .blacksky, .eurosky]

  private static func address(_ string: StaticString) -> URL {
    guard let url = URL(string: "\(string)") else {
      preconditionFailure("Invalid provider address: \(string)")
    }
    return url
  }
}

/// Where a new account will be created: a provider Catbird names, or an address
/// the person types.
enum AccountProviderChoice: Hashable, Sendable {
  case featured(AccountProvider)
  case custom

  var provider: AccountProvider? {
    if case let .featured(provider) = self { return provider }
    return nil
  }
}

/// The legal links shown at the foot of the sign-in screen.
struct PolicyLinks: Equatable, Sendable {
  let termsOfService: URL
  let privacyPolicy: URL?
  let communityGuidelines: URL?

  /// Catbird's own terms and privacy policy. Catbird has no community guidelines
  /// page; its Community Standards are the agreement shown before signing in.
  static var catbird: PolicyLinks {
    PolicyLinks(
      termsOfService: CommunityStandards.termsOfServiceURL,
      privacyPolicy: LegalConfig.privacyPolicyURL,
      communityGuidelines: nil
    )
  }

  /// A named provider's own policies once one is chosen for a new account,
  /// otherwise Catbird's: before a provider is chosen, when signing in (the
  /// provider is whichever one the handle belongs to), and for a typed address
  /// (that provider presents its terms on its own sign-up page).
  static func forSignIn(provider: AccountProvider?) -> PolicyLinks {
    guard let provider else { return .catbird }
    return PolicyLinks(
      termsOfService: provider.termsOfServiceURL,
      privacyPolicy: provider.privacyPolicyURL,
      communityGuidelines: provider.communityGuidelinesURL
    )
  }
}
