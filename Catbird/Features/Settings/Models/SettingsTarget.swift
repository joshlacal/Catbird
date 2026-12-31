/// Stable, non-localized identity for a retained setting, never a preference value.
public struct SettingsControlID: RawRepresentable, Hashable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct SettingsTarget: Hashable, Sendable {
  public let screen: SettingsScreenID
  public let control: SettingsControlID?
  public init(screen: SettingsScreenID, control: SettingsControlID? = nil) {
    self.screen = screen
    self.control = control
  }
}

struct SettingsSearchEntry: Identifiable {
  let title: String
  let breadcrumb: String
  let scope: String
  let aliases: [String]
  let target: SettingsTarget
  var id: SettingsTarget { target }
}
