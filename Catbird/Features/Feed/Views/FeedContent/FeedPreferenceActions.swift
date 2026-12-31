import SwiftUI

#if os(iOS)
  import UIKit

  extension FeedRowPreference {
    func swipeActions(theme: ThemeManager, traits: UITraitCollection) -> UISwipeActionsConfiguration {
      let colors = CatbirdThemeColors(
        colorScheme: traits.userInterfaceStyle == .dark ? .dark : .light, darkThemeMode: theme.darkThemeMode,
        accentOption: theme.currentAccentColor, isHighContrast: traits.accessibilityContrast == .high)
      let actions = Choice.allCases.reversed().map { choice in
        let action = UIContextualAction(style: .normal, title: nil) { _, _, completion in
          completion(self.submit(choice))
        }
        action.backgroundColor = UIColor(colors.semantic(choice == .more ? .success : .danger))
        action.image = UIImage(systemName: choice.symbol + ".fill")
        action.accessibilityLabel = choice.title
        return action
      }
      let configuration = UISwipeActionsConfiguration(actions: actions)
      configuration.performsFirstActionWithFullSwipe = false
      return configuration
    }
  }

  extension FeedCollectionViewControllerIntegrated {
    func confirmLessFeedback(_ confirm: @escaping @MainActor () -> Void) {
      guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
      let alert = UIAlertController(
        title: FeedRowPreference.confirmationTitle, message: FeedRowPreference.explanation, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(UIAlertAction(title: String(localized: "Show Less"), style: .default) { _ in confirm() })
      present(alert, animated: true)
    }
  }
#elseif os(macOS)
  struct MacFeedPreferenceActions: ViewModifier {
    let post: CachedFeedViewPost
    let manager: FeedStateManager
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.feedInteractionTarget) private var target
    @Environment(\.isReadOnlyPostPreview) private var isReadOnly
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentation = Presentation()

    @MainActor @Observable
    fileprivate final class Presentation {
      var isVisible = false
      var isActive = false
      var pending: (@MainActor () -> Void)?
    }

    func body(content: Content) -> some View {
      if let target, !isReadOnly, manager.appState === appState {
        let preference = preference(for: target)
        content
          .environment(\.feedPreference, preference)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let preference, preference.isCurrent {
              ForEach(FeedRowPreference.Choice.allCases, id: \.self) { choice in
                Button(choice.title, systemImage: choice.symbol + ".fill") {
                  preference.submit(choice)
                }
                .tint(theme.semantic(choice == .more ? .success : .danger))
              }
            }
          }
          .onScrollVisibilityChange(threshold: 0.01) { presentation.isVisible = $0 }
          .onChange(of: scenePhase, initial: true) { presentation.isActive = scenePhase == .active }
          .onDisappear {
            presentation.isVisible = false
            presentation.pending = nil
          }
          .alert(
            FeedRowPreference.confirmationTitle,
            isPresented: Binding(
              get: { presentation.pending != nil },
              set: { if !$0 { presentation.pending = nil } }
            ),
            presenting: presentation.pending
          ) { confirm in
            Button("Show Less") { confirm() }
            Button("Cancel", role: .cancel) {}
          } message: { _ in
            Text(FeedRowPreference.explanation)
          }
      } else {
        content
      }
    }

    private func preference(for target: FeedInteractionTarget) -> FeedRowPreference? {
      let postID = post.id
      return FeedRowPreference(
        post: post, target: target, viewerDID: sceneContext.accountDID, appState: appState,
        resolve: { [weak manager, weak presentation] in
          guard let manager, !manager.isCleanedUp, manager.appState.ageAccess.allows(.generalContent),
            let presentation, presentation.isVisible, presentation.isActive,
            let current = manager.post(withID: postID)
          else { return nil }
          return (current, manager.feedInteractionTarget)
        },
        confirmLess: { [weak presentation] confirm in presentation?.pending = confirm })
    }
  }
#endif
