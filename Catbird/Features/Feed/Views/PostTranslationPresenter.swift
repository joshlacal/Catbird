import Foundation
import Petrel
import SwiftUI

#if !targetEnvironment(macCatalyst)
  import Translation
#endif
#if os(iOS)
  import UIKit
#endif

// MARK: - Manual Post Translation

/// Helpers for manually translating a post's body text via Apple's system translation sheet.
enum PostManualTranslation {
  static var isSupported: Bool {
    #if targetEnvironment(macCatalyst)
      false
    #else
      true
    #endif
  }

  static var menuTitle: String {
    String(localized: "Translate", comment: "Post options menu item to translate the post text")
  }

  static let menuSystemImage = "translate"

  #if targetEnvironment(simulator)
    static var simulatorUnavailableMessage: String {
      String(
        localized: "Translation isn’t available in the iOS Simulator. Please test on a physical device.",
        comment: "Message shown when tapping Translate in the iOS Simulator"
      )
    }
  #endif

  /// Returns the post's original text when it can be translated with Apple's system sheet,
  /// or `nil` for empty, whitespace-only, non-post, or Mac Catalyst records.
  static func translatableText(for post: AppBskyFeedDefs.PostView) -> String? {
    guard isSupported,
      let feedPost = post.record.decoded(AppBskyFeedPost.self),
      !feedPost.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return nil
    }
    return feedPost.text
  }

  /// Opens Apple's system translation sheet on physical devices or shows an informative toast
  /// in the iOS Simulator where on-device translation models are unavailable.
  @MainActor
  static func trigger(postState: PostState, appState: AppState) {
    #if targetEnvironment(simulator)
      appState.toastManager.show(
        ToastItem(
          message: simulatorUnavailableMessage,
          icon: "exclamationmark.triangle.fill"
        )
      )
    #else
      postState.showingTranslationSheet = true
    #endif
  }
}

#if os(iOS)
  extension PostOptionsMenuContext {
    func translateAction(for post: AppBskyFeedDefs.PostView) -> UIAction? {
      guard PostManualTranslation.translatableText(for: post) != nil else {
        return nil
      }
      let postState = self.postState
      let appState = self.appState
      return UIAction.postOption(
        PostManualTranslation.menuTitle,
        systemImage: PostManualTranslation.menuSystemImage
      ) {
        PostManualTranslation.trigger(postState: postState, appState: appState)
      }
    }
  }
#endif

// MARK: - SwiftUI Menu Button

/// SwiftUI menu item for manually translating a post on macOS and other SwiftUI menu hosts.
struct PostTranslationMenuButton: View {
  let post: AppBskyFeedDefs.PostView
  let postState: PostState
  let appState: AppState

  var body: some View {
    if PostManualTranslation.translatableText(for: post) != nil {
      Button {
        PostManualTranslation.trigger(postState: postState, appState: appState)
      } label: {
        Label(PostManualTranslation.menuTitle, systemImage: PostManualTranslation.menuSystemImage)
      }

      Divider()
    }
  }
}

// MARK: - Translation Sheet Presenter

/// Presents Apple's system `.translationPresentation` sheet when `state.showingTranslationSheet`
/// is active, wrapped in `.deferredPresentations` so idle feed rows pay zero presentation overhead.
struct PostTranslationPresenter: ViewModifier {
  @Environment(AppState.self) private var appState
  @Bindable var state: PostState
  let post: AppBskyFeedDefs.PostView

  func body(content: Content) -> some View {
    #if targetEnvironment(macCatalyst)
      content
    #else
      let text = PostManualTranslation.translatableText(for: post) ?? ""
      content
        .deferredPresentations(when: state.showingTranslationSheet && !text.isEmpty) { anchor in
          anchor.translationPresentation(isPresented: $state.showingTranslationSheet, text: text)
        }
        .onChange(of: appState.userDID) {
          state.showingTranslationSheet = false
        }
    #endif
  }
}
