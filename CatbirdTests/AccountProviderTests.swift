import Foundation
import Testing

@testable import Catbird

@Suite("Account providers")
struct AccountProviderTests {
  @Test("Bluesky, Blacksky and Eurosky are offered by name, in that order")
  func featuredProviders() {
    #expect(AccountProvider.featured.map(\.name) == ["Bluesky", "Blacksky", "Eurosky"])
    #expect(Set(AccountProvider.featured.map(\.id)).count == AccountProvider.featured.count)
  }

  @Test("Sign-up starts on each provider's own account server")
  func serviceAddresses() {
    #expect(AccountProvider.bluesky.serviceURL.absoluteString == "https://bsky.social")
    #expect(AccountProvider.blacksky.serviceURL.absoluteString == "https://blacksky.app")
    #expect(AccountProvider.eurosky.serviceURL.absoluteString == "https://eurosky.social")
    #expect(AccountProvider.featured.map(\.displayHost) == ["bsky.social", "blacksky.app", "eurosky.social"])
  }

  @Test("Every provider address is a bare https origin or an https page", arguments: AccountProvider.featured)
  func addressesAreSecure(provider: AccountProvider) {
    let pages = [provider.termsOfServiceURL, provider.privacyPolicyURL, provider.communityGuidelinesURL]
      .compactMap { $0 }
    for url in pages + [provider.serviceURL] {
      #expect(url.scheme == "https")
      #expect(url.host() != nil)
    }
    #expect(provider.serviceURL.path().isEmpty)
    #expect(provider.termsOfServiceURL != provider.privacyPolicyURL)
  }

  @Test("A chosen provider's footer links are its own, not Bluesky's")
  func footerFollowsTheChosenProvider() {
    let blacksky = PolicyLinks.forSignIn(provider: .blacksky)
    #expect(blacksky.termsOfService == AccountProvider.blacksky.termsOfServiceURL)
    #expect(blacksky.privacyPolicy == AccountProvider.blacksky.privacyPolicyURL)
    #expect(blacksky.communityGuidelines == AccountProvider.blacksky.communityGuidelinesURL)

    for provider in [AccountProvider.blacksky, .eurosky] {
      let links = PolicyLinks.forSignIn(provider: provider)
      let hosts = [links.termsOfService, links.privacyPolicy, links.communityGuidelines]
        .compactMap { $0?.host() }
      #expect(!hosts.contains("bsky.social"))
    }
  }

  @Test("Eurosky has no community guidelines page, so the footer links none")
  func euroskyHasNoGuidelinesLink() {
    #expect(PolicyLinks.forSignIn(provider: .eurosky).communityGuidelines == nil)
  }

  @Test("With no named provider the footer links Catbird's own terms and privacy policy")
  func footerDefaultsToCatbird() {
    let links = PolicyLinks.forSignIn(provider: nil)
    #expect(links == .catbird)
    #expect(links.termsOfService.host() == "catbird.blue")
    #expect(links.privacyPolicy?.host() == "catbird.blue")
    #expect(links.communityGuidelines == nil)
  }

  @Test("Only a named choice carries a provider")
  func choiceProvider() {
    #expect(AccountProviderChoice.featured(.eurosky).provider == .eurosky)
    #expect(AccountProviderChoice.custom.provider == nil)
  }
}
