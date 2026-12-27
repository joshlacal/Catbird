import SwiftUI

/// Why part of a tile may be missing: it reached for something Lockdown Mode removes.
struct TileRestrictedFeatureNotice: View {
  let onDismiss: () -> Void

  var body: some View {
    CatbirdNotice(
      tone: .info,
      title: "Part of this tile is off",
      message:
        "Catbird turns off 3D graphics, sound effects, storage and WebAssembly in tiles so they can’t reach the network.",
      onDismiss: onDismiss
    )
    .padding(Space.sm)
    .accessibilityIdentifier("webtiles.restrictedNotice")
  }
}
