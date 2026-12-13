//
//  PostListSlotHosting.swift
//  Catbird
//
//  Observable slot holders for post list header, pinned header, and empty views so
//  UIHostingConfiguration mounts once per dequeue and updates in place.
//

#if os(iOS)
import Observation
import SwiftUI

@MainActor
@Observable
final class PostListSlotState {
  var content: AnyView?
  var environment = EnvironmentValues()
  var appState: AppState?

  var hasContent: Bool {
    content != nil
  }

  func updateContent(_ newContent: AnyView?) {
    if content == nil, newContent == nil { return }
    content = newContent
  }
}

struct PostListSlotHostView: View {
  let slot: PostListSlotState
  var invalidateHeight: (() -> Void)?

  var body: some View {
    // Keep invalidateFeedRowHeight inside .environment(\.self, slot.environment) so
    // the base environment copy does not overwrite the per-cell callback.
    let sizedContent = (slot.content ?? AnyView(EmptyView()))
      .environment(\.invalidateFeedRowHeight, invalidateHeight)
    let accountID = slot.appState?.userDID
    if let appState = slot.appState {
      sizedContent
        .trackingModerationPolicy(of: appState)
        .applyAppStateEnvironment(appState)
        .environment(\.fontManager, appState.fontManager)
        .environment(\.self, slot.environment)
        .id(accountID)
    } else {
      sizedContent
        .environment(\.self, slot.environment)
        .id(accountID)
    }
  }
}
#endif
