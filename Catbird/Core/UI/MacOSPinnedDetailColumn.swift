//
//  MacOSPinnedDetailColumn.swift
//  Catbird
//
//  Independent side-by-side detail navigation column for pinned content on macOS (>= 800pt).
//

#if os(macOS)
  import SwiftUI

  /// Independent navigation column for the pinned detail pane on macOS (`>= 800pt`).
  struct MacOSPinnedDetailColumn: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    @Environment(\.catbirdTheme) private var theme

    let pinnedRoot: CatbirdRoute
    let pinnedState: PinnedDetailPaneState
    let onReplaceFromPrimary: (() -> Void)?

    @MainActor
    static func dismissPinnedRoot(
      pinnedState: PinnedDetailPaneState,
      sceneContext: SceneNavigationContext?
    ) {
      pinnedState.unpin()
      sceneContext?.isDetailPanePinned = pinnedState.isPinned
    }

    var body: some View {
      let substackBinding = pinnedState.pinnedSubstackPathBinding
      VStack(spacing: 0) {
        headerBar
        CatbirdHairline()
        NavigationStack(path: substackBinding) {
          NavigationHandler.viewForRoute(
            pinnedRoot,
            path: substackBinding,
            appState: appState
          )
          .modifier(CatbirdRouteDestinationModifier(appState: appState, path: substackBinding))
        }
        .environment(\.dismissPinnedDetailRoot) {
          Self.dismissPinnedRoot(pinnedState: pinnedState, sceneContext: sceneContext)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(theme.surface(.canvas))
      .accessibilityIdentifier("macos.pinnedDetailColumn")
    }

    private var headerBar: some View {
      HStack(spacing: Space.sm) {
        if pinnedState.pinnedRoutes.count > 1 {
          Button {
            _ = pinnedState.popPinnedSubstack()
          } label: {
            Image(systemName: "chevron.backward")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .catbirdMinHitTarget()
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            String(localized: "Back in Pinned Pane", comment: "Back button label inside the pinned detail column.")
          )
        }

        Image(systemName: "pin.fill")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.accentText)
          .accessibilityHidden(true)

        Text(MacOSDetailRouter.title(for: pinnedState.pinnedTopRoute ?? pinnedRoot))
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Spacer(minLength: Space.sm)

        if let onReplaceFromPrimary {
          Button(action: onReplaceFromPrimary) {
            Image(systemName: "arrow.right.to.line")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .catbirdMinHitTarget()
          }
          .buttonStyle(.plain)
          .help(Text("Replace Pinned Pane with Current View", comment: "Tooltip to replace the pinned pane."))
          .accessibilityLabel(
            String(localized: "Replace Pinned Pane", comment: "Accessibility label to replace the pinned pane.")
          )
        }

        Button {
          Self.dismissPinnedRoot(pinnedState: pinnedState, sceneContext: sceneContext)
        } label: {
          Image(systemName: "pin.slash")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .catbirdMinHitTarget()
        }
        .buttonStyle(.plain)
        .help(Text("Unpin Detail Pane (⇧⌘P)", comment: "Tooltip for unpinning the detail column."))
        .accessibilityLabel(
          String(localized: "Unpin Detail Pane", comment: "Accessibility label to unpin the detail column.")
        )
        .accessibilityIdentifier("macos.pinnedDetailColumn.unpin")
      }
      .padding(.horizontal, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .background(theme.surface(.card))
    }
  }
#endif
