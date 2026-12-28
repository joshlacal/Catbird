import SwiftUI

/// Scope view-owned tasks and caches to this sign-in, even after the same
/// account replaces its client. A private shortcut survives reauthentication.
struct CommunityPageScope: Hashable {
  let account: String
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let client: ObjectIdentifier?

  /// Reauthentication can rebuild suggestions for the same account.
  /// An open setup sheet can never switch to a different account.
  func canBindSetup(replacing previous: Self?) -> Bool {
    !account.isEmpty && (previous == nil || previous?.account == account)
  }
}

extension CommunityPageScope {
  @MainActor
  init(_ appState: AppState) {
    account = appState.userDID
    client = appState.atProtoClient.map { ObjectIdentifier($0) }
  }
}

/// The same one-tap row works in Search, the directory and nearby communities.
/// A summary has no verified author or post. Only its catalog metadata belongs here.
struct CommunityBrowseRow: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  let title: String
  let description: String
  let scene: String
  let symbol: String
  var isSaved = false
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(alignment: .top, spacing: Space.md) {
        if !typeSize.isAccessibilitySize {
          CatbirdKindMark(
            systemImage: symbol.isEmpty ? "person.2" : symbol, hue: .laurel, size: AvatarSize.lg)
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(verbatim: title)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
              .frame(maxWidth: .infinity, alignment: .leading)
            if isSaved {
              Image(systemName: "bookmark.fill")
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.accentText)
                .accessibilityHidden(true)
            }
            Image(systemName: "chevron.forward")
              .appFont(AppTextRole.footnote.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))
              .accessibilityHidden(true)
          }
          if !description.isEmpty && description != title {
            Text(verbatim: description)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          } else if !scene.isEmpty && scene != title {
            Text(verbatim: scene)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isSaved ? Text("Saved on this device") : Text(""))
    .accessibilityHint("Opens this community")
  }
}

struct CommunityLoadingRow: View {
  @Environment(\.catbirdTheme) private var theme
  let label: LocalizedStringKey

  var body: some View {
    HStack(spacing: Space.sm) {
      BirdSpinner(size: AvatarSize.md, mood: .thinking)
        .accessibilityHidden(true)
      Text(label)
        .appFont(AppTextRole.callout)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
    .accessibilityElement(children: .combine)
  }
}
