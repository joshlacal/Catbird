import SwiftUI

/// Segmented `Shared Media & Links` gallery (Media, Links, Posts) shared across MLS and Bluesky DMs
/// on both iOS and macOS.
struct ChatSharedGalleryView: View {
  @Environment(\.catbirdTheme) var theme
  @Environment(\.openURL) var openURL
  @Environment(\.dismiss) var dismiss

  let conversationTitle: String
  let items: [ChatSharedGalleryItem]
  let isLoading: Bool
  let canLoadOlderHistory: Bool
  let isLoadingOlderHistory: Bool
  let onLoadOlderHistory: (() -> Void)?
  let onJumpToMessage: (ChatSharedGalleryItem) -> Void
  let onOpenPostURI: ((String) -> Void)?

  @State var selectedSegment: ChatSharedGallerySegment = .media

  init(
    conversationTitle: String,
    items: [ChatSharedGalleryItem],
    isLoading: Bool = false,
    canLoadOlderHistory: Bool = false,
    isLoadingOlderHistory: Bool = false,
    onLoadOlderHistory: (() -> Void)? = nil,
    onJumpToMessage: @escaping (ChatSharedGalleryItem) -> Void,
    onOpenPostURI: ((String) -> Void)? = nil
  ) {
    self.conversationTitle = conversationTitle
    self.items = items
    self.isLoading = isLoading
    self.canLoadOlderHistory = canLoadOlderHistory
    self.isLoadingOlderHistory = isLoadingOlderHistory
    self.onLoadOlderHistory = onLoadOlderHistory
    self.onJumpToMessage = onJumpToMessage
    self.onOpenPostURI = onOpenPostURI
  }

  var filteredItems: [ChatSharedGalleryItem] {
    items.filter { $0.segment == selectedSegment }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker(
          String(localized: "Shared category", comment: "Segmented control for Media, Links, and Posts"),
          selection: $selectedSegment
        ) {
          ForEach(ChatSharedGallerySegment.allCases) { segment in
            Text(segment.title).tag(segment)
          }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .accessibilityIdentifier("sharedGallery.segmentedPicker")

        CatbirdHairline(extent: .fullWidth)

        contentBody
      }
      .background(theme.surface(.canvas))
      .navigationTitle(String(localized: "Shared Media & Links", comment: "Title of shared gallery sheet"))
      .modifier(GalleryNavigationBarTitleModifier())
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(String(localized: "Done", comment: "Dismisses shared gallery")) {
            dismiss()
          }
        }
      }
    }
  }

  @ViewBuilder
  private var contentBody: some View {
    if isLoading && items.isEmpty {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if filteredItems.isEmpty {
      emptyStateView
    } else {
      ScrollView {
        VStack(spacing: Space.lg) {
          switch selectedSegment {
          case .media:
            mediaGrid
          case .links:
            linksList
          case .posts:
            postsList
          }

          if let onLoadOlderHistory, canLoadOlderHistory {
            loadOlderHistoryFooter(action: onLoadOlderHistory)
          }
        }
        .padding(Space.lg)
      }
    }
  }

  @ViewBuilder
  private var emptyStateView: some View {
    VStack(spacing: Space.lg) {
      switch selectedSegment {
      case .media:
        CatbirdEmptyState(
          "No Shared Media",
          message: "Photos, GIFs, and voice messages shared in this chat will appear here."
        )
      case .links:
        CatbirdEmptyState(
          "No Shared Links",
          message: "Links shared in this conversation will appear here."
        )
      case .posts:
        CatbirdEmptyState(
          "No Shared Posts",
          message: "Bluesky posts shared in this conversation will appear here."
        )
      }
      if let onLoadOlderHistory, canLoadOlderHistory {
        loadOlderHistoryFooter(action: onLoadOlderHistory)
      }
    }
  }

  private func loadOlderHistoryFooter(action: @escaping () -> Void) -> some View {
    Group {
      if isLoadingOlderHistory {
        ProgressView()
          .controlSize(.small)
      } else {
        Button(action: action) {
          Text("Load older messages", comment: "Loads older Bluesky DM history for shared gallery")
        }
        .buttonStyle(.catbird(.secondary, size: .sm))
      }
    }
    .padding(.bottom, Space.lg)
  }
}

private struct GalleryNavigationBarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
