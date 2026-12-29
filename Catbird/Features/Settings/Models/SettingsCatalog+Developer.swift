import Foundation

extension SettingsCatalog {
  static func applyDeveloperCatalog(
    to rows: inout [SettingsSearchEntry],
    thisDeviceScope: String
  ) {
    let extraAliases = ["developer", "atproto", "inspector"]
    if let index = rows.firstIndex(where: { $0.target == SettingsTarget(screen: .advanced, control: nil) }) {
      let existing = rows[index]
      rows[index] = SettingsSearchEntry(
        title: existing.title,
        breadcrumb: existing.breadcrumb,
        scope: existing.scope,
        aliases: existing.aliases + extraAliases,
        target: existing.target
      )
    }
    rows.append(
      SettingsSearchEntry(
        title: String(localized: "ATProto Developer Mode", comment: "Settings search entry."),
        breadcrumb: SettingsScreenID.advanced.title,
        scope: thisDeviceScope,
        aliases: [
          "ATProto Developer Mode", "developer", "developer mode", "atproto",
          "record inspector", "json", "cid", "did", "via"
        ],
        target: SettingsTarget(
          screen: .advanced,
          control: SettingsControlID(rawValue: "advanced.atprotoDeveloperMode")
        )
      )
    )
  }
}
