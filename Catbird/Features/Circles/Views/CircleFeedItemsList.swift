//
//  CircleFeedItemsList.swift
//  Catbird
//

import PetrelCatbird
import SwiftUI

/// Shared paginated list of `CircleFeedItemRow` entries with hairline dividers
/// and trailing loading indicator for both single-Circle and unified feeds.
struct CircleFeedItemsList: View {
  let model: CircleFeedModel
  @Binding var path: CatbirdNavigationPath
  @Environment(AppState.self) private var appState

  var body: some View {
    // A post variant this build cannot read has no URI; key it by position.
    ForEach(Array(model.items.enumerated()), id: \.element.post.feedRowKey) { index, item in
      let opened = item.post.postURI.flatMap { model.opened[$0] }
      let retryError = item.post.postURI.flatMap { model.retryErrors[$0] }
      CircleFeedItemRow(
        item: item,
        opened: opened,
        ownerHandle: model.ownerHandle(for: item.circle),
        retryError: retryError,
        path: $path,
        appState: appState,
        onRetry: {
          Task {
            await model.retryPost(item)
          }
        }
      )
      .id(CircleFeedItemRow.identity(item: item, opened: opened))
      .onAppear {
        if index >= model.items.count - 3 {
          Task {
            try? await model.loadMore()
          }
        }
      }

      CatbirdHairline()
    }

    if model.isLoading && !model.items.isEmpty {
      ProgressView()
        .padding(Space.lg)
    }
  }
}
