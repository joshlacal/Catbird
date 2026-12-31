import Petrel
import SwiftUI
import Testing
@testable import Catbird

@Suite("VerificationBadge.kind")
struct VerificationBadgeTests {
  private static let regularDID = try! DID(didString: "did:plc:abcdefghijklmnopqrstuvwx")
  private static let selfDID = try! DID(didString: VerificationBadge.selfVerifiedDID)

  private func state(verified: String, trustedVerifier: String) -> AppBskyActorDefs.VerificationState {
    AppBskyActorDefs.VerificationState(
      verifications: [],
      verifiedStatus: verified,
      trustedVerifierStatus: trustedVerifier
    )
  }

  @Test func nilStateNoBadge() {
    #expect(VerificationBadge.kind(for: nil, did: Self.regularDID) == nil)
  }

  @Test func neitherValidNoBadge() {
    let s = state(verified: "none", trustedVerifier: "none")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID) == nil)
  }

  @Test func verifiedOnlyIsRegular() {
    let verifiedState = state(verified: "valid", trustedVerifier: "none")
    #expect(VerificationBadge.kind(for: verifiedState, did: Self.regularDID) == .regular)
  }

  @Test func trustedVerifierWinsOverRegular() {
    let s = state(verified: "valid", trustedVerifier: "valid")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID) == .trustedVerifier)
  }

  @Test func trustedVerifierWithoutRegularStillShows() {
    let s = state(verified: "none", trustedVerifier: "valid")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID) == .trustedVerifier)
  }

  @Test func selfDidFallsBackToRegular() {
    #expect(VerificationBadge.kind(for: nil, did: Self.selfDID) == .regular)
  }

  @Test func invalidStatusesIgnored() {
    let s = state(verified: "invalid", trustedVerifier: "invalid")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID) == nil)
  }

  @Test func hideBadgesHidesAllKinds() {
    let s = state(verified: "valid", trustedVerifier: "valid")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID, hideBadges: true) == nil)
    #expect(VerificationBadge.kind(for: nil, did: Self.selfDID, hideBadges: true) == nil)
    #expect(VerificationBadge.inlineText(for: s, did: Self.regularDID, hideBadges: true) == nil)
  }

  @Test func hideBadgesFalseShowsBadges() {
    let s = state(verified: "valid", trustedVerifier: "valid")
    #expect(VerificationBadge.kind(for: s, did: Self.regularDID, hideBadges: false) == .trustedVerifier)
    #expect(VerificationBadge.inlineText(for: s, did: Self.regularDID, hideBadges: false) != nil)
  }

  @Test func inlineTextResolvesAcrossThemesAndHighContrast() {
    let verifiedState = state(verified: "valid", trustedVerifier: "none")
    let lightTheme = CatbirdThemeColors.resolve(colorScheme: .light, isHighContrast: false)
    let darkTheme = CatbirdThemeColors.resolve(colorScheme: .dark, isHighContrast: false)
    let highContrastTheme = CatbirdThemeColors.resolve(colorScheme: .light, isHighContrast: true)

    #expect(VerificationBadge.inlineText(for: verifiedState, did: Self.regularDID, theme: lightTheme) != nil)
    #expect(VerificationBadge.inlineText(for: verifiedState, did: Self.regularDID, theme: darkTheme) != nil)
    #expect(VerificationBadge.inlineText(for: verifiedState, did: Self.regularDID, theme: highContrastTheme) != nil)
    #expect(lightTheme.hue(.sky).inkSRGB != darkTheme.hue(.sky).inkSRGB)
    #expect(lightTheme.hue(.sky).inkSRGB != highContrastTheme.hue(.sky).inkSRGB)
  }

  @Test func mediaOverlayTokensDifferentiateContrast() {
    let standard = CatbirdThemeColors.resolve(colorScheme: .light, isHighContrast: false)
    let highContrast = CatbirdThemeColors.resolve(colorScheme: .light, isHighContrast: true)

    #expect(standard.mediaOverlayScrim != highContrast.mediaOverlayScrim)
    #expect(standard.onMediaOverlay == highContrast.onMediaOverlay)
  }
}
