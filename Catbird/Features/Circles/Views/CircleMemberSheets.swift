import CatbirdMLSCore
import Petrel
import PetrelCatbird
import SwiftUI

/// The owner checks once who is in an encrypted Circle. Nobody gets a key or
/// can be posted to from this device until they confirm.
struct CircleConfirmMembersSheet: View {
  let circleName: String
  let roster: CircleRoster
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let onCancel: () -> Void
  /// The included DIDs and whether later additions see earlier posts.
  let onConfirm: (Set<String>, Bool) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var included: Set<String>
  @State private var newMembersSeeHistory: Bool

  private let entries: [CircleConfirmationEntry]

  init(
    circleName: String, roster: CircleRoster,
    profiles: [String: AppBskyActorDefs.ProfileViewDetailed],
    onCancel: @escaping () -> Void, onConfirm: @escaping (Set<String>, Bool) -> Void
  ) {
    self.circleName = circleName
    self.roster = roster
    self.profiles = profiles
    self.onCancel = onCancel
    self.onConfirm = onConfirm
    let entries = CircleConfirmationEntry.entries(for: roster)
    self.entries = entries
    _included = State(initialValue: Set(entries.filter(\.startsIncluded).map(\.id)))
    _newMembersSeeHistory = State(initialValue: roster.needsConfirmation != .noList && roster.newMembersSeeHistory)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          VStack(alignment: .leading, spacing: Space.sm) {
            Text(CircleMemberListCopy.confirmTitle(circle: circleName))
              .appFont(AppTextRole.title3.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .accessibilityAddTraits(.isHeader)
            Text(CircleMemberListCopy.confirmExplanation(roster.needsConfirmation ?? .noList))
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        Section {
          if entries.isEmpty {
            Text("No additional members yet.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          ForEach(entries) { entry in
            Toggle(isOn: inclusion(of: entry)) {
              CircleMemberIdentity(did: entry.did, profile: profiles[entry.id], detail: detail(entry.standing))
            }
          }
        }
        Section {
          Toggle(CircleManagementCopy.historyToggleLabel, isOn: $newMembersSeeHistory)
            .appFont(AppTextRole.body)
        }
      }
      .navigationTitle("Members")
      .catbirdSheetToolbar(
        onCancel: onCancel, confirmTitle: "Confirm",
        onConfirm: { onConfirm(included, newMembersSeeHistory) }
      )
    }
    .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    .accessibilityIdentifier("circleManagement.confirmSheet")
  }

  private func inclusion(of entry: CircleConfirmationEntry) -> Binding<Bool> {
    Binding(
      get: { included.contains(entry.id) },
      set: { isOn in
        if isOn { included.insert(entry.id) } else { included.remove(entry.id) }
      }
    )
  }

  private func detail(_ standing: CircleConfirmationEntry.Standing) -> String? {
    switch standing {
    case .onBothLists, .nothingToCompare: return nil
    case .onlyOnServer: return CircleMemberListCopy.onlyOnServer
    case .notOnServer: return CircleMemberListCopy.notOnServer
    }
  }
}

/// The people about to be added to an encrypted Circle.
struct CirclePendingAdd: Identifiable {
  let id = UUID()
  let dids: [DID]
}

/// Says what the added people will see, and asks about the time someone was
/// removed when adding them back.
struct CircleAddMembersSheet: View {
  let dids: [DID]
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let seesEarlierPosts: Bool
  let includesRemovedMember: Bool
  let onCancel: () -> Void
  /// Whether people added back also see posts from while they were removed.
  let onAdd: (Bool) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var includeMissedPosts = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          ForEach(dids, id: \.self) { did in
            CircleMemberIdentity(did: did, profile: profiles[did.didString()])
          }
        } footer: {
          Text(seesEarlierPosts ? CircleMemberListCopy.seesEarlierPosts : CircleMemberListCopy.seesNewPosts)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        if includesRemovedMember {
          Section {
            Toggle(CircleMemberListCopy.includeMissedPosts, isOn: $includeMissedPosts)
              .appFont(AppTextRole.body)
              .accessibilityIdentifier("circleManagement.includeMissedPosts")
          }
        }
      }
      .navigationTitle("Add Members")
      .catbirdSheetToolbar(
        onCancel: onCancel, confirmTitle: "Add", onConfirm: { onAdd(includeMissedPosts) }
      )
    }
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true)
  }
}
