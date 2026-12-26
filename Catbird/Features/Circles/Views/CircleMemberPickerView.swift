import Petrel
import SwiftUI

/// Multi-select profile picker for Circle membership, backed by typeahead
/// actor search. Presents the native searchable-list pattern used elsewhere
/// in the app (MLS group creation, starter packs): search field always
/// visible, checkmark rows to toggle selection, selected people listed when
/// the search field is empty.
struct CircleMemberPickerView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  /// Ordered selection, insertion order preserved.
  @Binding var selection: [AppBskyActorDefs.ProfileViewBasic]

  /// DIDs that cannot be selected (existing Circle members). The signed-in
  /// user is always excluded: the owner is an implicit member.
  var excludedDIDs: Set<String> = []

  /// Total member cap for the Circle, counting `excludedDIDs` toward it.
  var maxMembers: Int = 150

  /// Optional footer shown under the selection (e.g. the history disclosure).
  var disclosure: String?

  @State private var searchText = ""
  @State private var search = PickerSearch<AppBskyActorDefs.ProfileViewBasic>()

  private var selectedDIDs: Set<String> {
    Set(selection.map { $0.did.didString() })
  }

  private var remainingCapacity: Int {
    max(0, maxMembers - excludedDIDs.count - selection.count)
  }

  var body: some View {
    NavigationStack {
      List {
        if search.isIdle {
          selectedSection
        } else {
          PickerSearchResults(search: search, id: \.did, footer: capacityNote) { resultRow($0) }
        }
      }
      .modifier(CircleMemberPickerPlatformModifier(searchText: $searchText))
      .navigationTitle("Add Members")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            dismiss()
          }
          .appFont(AppTextRole.body.weight(.semibold))
          .accessibilityLabel("Finish selecting members")
        }
      }
      .safeAreaInset(edge: .bottom) {
        if !selection.isEmpty {
          addPeopleBar
        }
      }
      .autocorrectionDisabled()
      .onChange(of: searchText) {
        search.updatePeople(searchText, in: appState)
      }
    }
  }

  private var confirmButtonTitle: String {
    selection.count == 1
      ? String(localized: "Add 1 Person", comment: "Bottom action bar button when 1 Circle member is selected.")
      : String(localized: "Add \(selection.count) People", comment: "Bottom action bar button when multiple Circle members are selected.")
  }

  private var addPeopleBar: some View {
    VStack(spacing: 0) {
      CatbirdHairline()
      Button {
        dismiss()
      } label: {
        Text(confirmButtonTitle)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .accessibilityLabel(confirmButtonTitle)
      .accessibilityHint("Confirms your member selection and closes the picker")
    }
    .background(catbirdTheme.surface(.elevated))
  }

  // MARK: - Sections

  @ViewBuilder
  private var selectedSection: some View {
    if selection.isEmpty {
      CatbirdEmptyState("No Members Yet", message: "Search for people to add to this Circle.")
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    } else {
      Section {
        ForEach(selection, id: \.did) { profile in
          PersonPickerRow(person: profile) {
            PickerRemoveButton(name: profile.pickerName) { remove(profile) }
          }
        }
      } header: {
        Text(
          "Selected (\(selection.count))",
          comment: "Section header in the Circle member picker showing selected member count — %1$lld is the number of selected profiles."
        )
      } footer: {
        if let disclosure {
          Text(disclosure)
        }
      }
    }
  }

  private var capacityNote: Text? {
    guard remainingCapacity == 0 else { return nil }
    return Text(
      "This Circle has reached its \(maxMembers)-member limit.",
      comment:
        "Footer in the Circle member picker when maximum capacity is reached — %1$lld is the maximum member count."
    )
  }

  private func resultRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
    let did = profile.did.didString()
    // The owner and the current members have their check already, and it stays.
    let isMember = did == appState.userDID || excludedDIDs.contains(did)
    let isSelected = isMember || selectedDIDs.contains(did)
    let isLocked = isMember || (!isSelected && remainingCapacity == 0)

    return Button {
      toggle(profile)
    } label: {
      PersonPickerRow(person: profile) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(isSelected ? catbirdTheme.accentChrome : catbirdTheme.text(.tertiary))
      }
    }
    .buttonStyle(.plain)
    .disabled(isLocked)
    .opacity(isLocked ? 0.4 : 1)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityLabel(Text(verbatim: profile.pickerName))
    .accessibilityHint(isLocked ? Text(verbatim: "") : tapHint(isSelected: isSelected))
  }

  private func tapHint(isSelected: Bool) -> Text {
    isSelected
      ? Text("Selected. Tap to deselect.", comment: "Accessibility hint on a selected row in the Circle member picker.")
      : Text("Tap to select.", comment: "Accessibility hint on an unselected row in the Circle member picker.")
  }

  // MARK: - Selection

  private func toggle(_ profile: AppBskyActorDefs.ProfileViewBasic) {
    if selectedDIDs.contains(profile.did.didString()) {
      remove(profile)
    } else if remainingCapacity > 0 {
      selection.append(profile)
    }
  }

  private func remove(_ profile: AppBskyActorDefs.ProfileViewBasic) {
    selection.removeAll { $0.did.didString() == profile.did.didString() }
  }
}

private struct CircleMemberPickerPlatformModifier: ViewModifier {
  @Binding var searchText: String

  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .listStyle(.insetGrouped)
      .navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $searchText,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search by name or handle"
      )
      .searchPresentationToolbarBehavior(.avoidHidingContent)
      .textInputAutocapitalization(.never)
    #else
    content
      .listStyle(.inset)
      .searchable(text: $searchText, prompt: "Search by name or handle")
      .searchPresentationToolbarBehavior(.avoidHidingContent)
    #endif
  }
}
