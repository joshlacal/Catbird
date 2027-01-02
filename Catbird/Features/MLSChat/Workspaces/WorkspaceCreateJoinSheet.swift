import SwiftUI

/// `+` Action Sheet providing the three Workspace entry paths:
/// (a) Create Workspace (`groups.catbird.blue` w/ Option 5A admission JWT via `nest`, or BYO host)
/// (b) Enable Channels on Your Groups (joined Tidder/ATProtoDrive/BYO groups without channels)
/// (c) Join Workspace (handle, DID, or invite link — resolving `#atproto_pds` dynamically)
struct WorkspaceCreateJoinSheet: View {
  enum Tab: String, CaseIterable, Identifiable, Sendable {
    case create
    case enableExisting
    case join

    var id: String { rawValue }

    var title: String {
      switch self {
      case .create: return String(localized: "Create", comment: "Create workspace sheet tab.")
      case .enableExisting: return String(localized: "Your Groups", comment: "Enable channels on existing groups tab.")
      case .join: return String(localized: "Join", comment: "Join workspace sheet tab.")
      }
    }

    var systemImage: String {
      switch self {
      case .create: return "plus.circle"
      case .enableExisting: return "sparkles"
      case .join: return "link"
      }
    }
  }

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  @State private var selectedTab: Tab

  private let initialIdentifier: String

  init(store: WorkspaceStore, initialTab: Tab = .create, initialIdentifier: String = "") {
    self.store = store
    self.initialIdentifier = initialIdentifier
    self._selectedTab = State(initialValue: initialTab)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        tabPickerBar
        CatbirdHairline(axis: .horizontal)

        switch selectedTab {
        case .create:
          WorkspaceCreateFormTab(store: store, onCompleted: { dismiss() })
        case .enableExisting:
          WorkspaceEnableGroupsTab(store: store, onCompleted: { dismiss() })
        case .join:
          WorkspaceJoinFormTab(store: store, onCompleted: { dismiss() }, joinIdentifier: initialIdentifier)
        }
      }
      .background(theme.surface(.canvas))
      .navigationTitle(Text("Workspaces", comment: "Navigation title for the Create/Join Workspace sheet."))
      .catbirdSheetToolbar(
        cancelTitle: "Close",
        onCancel: { dismiss() }
      )
      .task {
        await store.refreshIfPermitted(appState: appState, forceUserInitiated: true)
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.createJoinSheet")
  }

  private var tabPickerBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(Tab.allCases) { tab in
          CatbirdChip(
            title: Text(verbatim: tab.title),
            systemImage: tab.systemImage,
            isSelected: selectedTab == tab,
            size: .md
          ) {
            selectedTab = tab
          }
          .accessibilityIdentifier("workspaces.sheet.tab.\(tab.rawValue)")
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .background(theme.surface(.canvas))
  }
}
