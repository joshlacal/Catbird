import CatbirdShared
import Foundation
import Testing

@Suite("APNsEnvironment (CatbirdShared)")
struct APNsEnvironmentTests {
  /// A provisioning profile is a signed container with a property list in plain text inside
  /// it. The fixture surrounds the property list with bytes that are not text, as the
  /// signature does in a real profile.
  private func profile(entitlements: String) -> Data {
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0">
      <dict>
        <key>Name</key>
        <string>Fixture</string>
        <key>Entitlements</key>
        <dict>
          \(entitlements)
          <key>application-identifier</key>
          <string>TEAMID.blue.catbird</string>
        </dict>
      </dict>
      </plist>
      """
    var data = Data([0x30, 0x82, 0x3A, 0xFF, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D])
    data.append(Data(plist.utf8))
    data.append(Data([0xA0, 0x82, 0x0D, 0xFE, 0x00, 0xFF, 0x31, 0x82]))
    return data
  }

  private func pushEntitlement(_ value: String) -> String {
    "<key>aps-environment</key><string>\(value)</string>"
  }

  @Test("A Release build signed for development registers for the development push service")
  func developmentProfileSelectsDevelopment() {
    let environment = APNsEnvironment.resolve(
      embeddedProfile: profile(entitlements: pushEntitlement("development")),
      isSimulator: false,
      buildDefault: .production
    )
    #expect(environment == .development)
  }

  @Test("A Debug build signed for ad hoc distribution registers for the production push service")
  func productionProfileSelectsProduction() {
    let environment = APNsEnvironment.resolve(
      embeddedProfile: profile(entitlements: pushEntitlement("production")),
      isSimulator: false,
      buildDefault: .development
    )
    #expect(environment == .production)
  }

  @Test("A store build, which carries no profile, registers for the production push service")
  func missingProfileSelectsProduction() {
    let environment = APNsEnvironment.resolve(
      embeddedProfile: nil,
      isSimulator: false,
      buildDefault: .development
    )
    #expect(environment == .production)
  }

  @Test("A simulator registers for the development push service")
  func simulatorSelectsDevelopment() {
    let environment = APNsEnvironment.resolve(
      embeddedProfile: nil,
      isSimulator: true,
      buildDefault: .production
    )
    #expect(environment == .development)
  }

  @Test("A profile that can't be read leaves the choice to the build configuration")
  func unreadableProfileUsesBuildDefault() {
    let unreadable = Data([0x30, 0x82, 0x00, 0xFF, 0x3C, 0x3F, 0x78])
    #expect(
      APNsEnvironment.resolve(embeddedProfile: unreadable, isSimulator: false, buildDefault: .development)
        == .development
    )
    #expect(
      APNsEnvironment.resolve(embeddedProfile: unreadable, isSimulator: false, buildDefault: .production)
        == .production
    )
  }

  @Test("A profile without the push entitlement leaves the choice to the build configuration")
  func profileWithoutPushEntitlementUsesBuildDefault() {
    let withoutPush = profile(entitlements: "")
    #expect(
      APNsEnvironment.resolve(embeddedProfile: withoutPush, isSimulator: false, buildDefault: .development)
        == .development
    )
    #expect(
      APNsEnvironment.resolve(embeddedProfile: withoutPush, isSimulator: false, buildDefault: .production)
        == .production
    )
  }
}
