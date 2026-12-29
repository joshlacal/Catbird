import SwiftUI

/// Gives the macOS sheet a usable size; a no-op elsewhere.
struct WelcomeSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 680, idealWidth: 740, minHeight: 560, idealHeight: 600)
    #else
      content
    #endif
  }
}

struct WelcomeInlineToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

/// Shared sheet presenter for `ScenePeekSheet`.
struct WelcomeOnboardingSheetsModifier: ViewModifier {
  let viewModel: SceneOnboardingViewModel?

  func body(content: Content) -> some View {
    content
      .sheet(
        item: Binding(
          get: { viewModel?.activePeek },
          set: { next in
            if next == nil {
              viewModel?.closePeek()
            }
          }
        )
      ) { peek in
        if let activeViewModel = viewModel {
          ScenePeekSheet(
            state: peek,
            selectionWeight: activeViewModel.selectionWeight(for: peek.community.communityId),
            memberSections: activeViewModel.peekMemberSections,
            lineupHeading: { count in activeViewModel.peekLineupHeading(count: count) },
            profilesByDID: activeViewModel.sceneProfiles.profilesByDID,
            isAccountSelected: { did in activeViewModel.isAccountSelected(did) },
            onTogglePick: { activeViewModel.toggleCommunity(peek.community) },
            onToggleBoost: { activeViewModel.toggleHeartBoost(for: peek.community) },
            onTogglePinAuthor: { did in activeViewModel.togglePinAuthor(did: did) },
            onOpenNeighbor: { neighbor in
              Task { await activeViewModel.openPeek(for: neighbor) }
            },
            onMemberAppear: { did in activeViewModel.requestPeekProfiles(aroundMember: did) },
            onClose: { activeViewModel.closePeek() }
          )
          .catbirdSheetChrome(detents: [.medium, .large])
        }
      }
  }
}
