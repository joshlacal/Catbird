//
//  StarterPackCardView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/19/25.
//

import SwiftUI
import Petrel

/// A starter pack shared in a post. Opens the pack.
struct StarterPackCardView: View {
  let starterPack: AppBskyGraphDefs.StarterPackViewBasic
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    Button {
      path.append(NavigationDestination.starterPack(starterPack.uri))
    } label: {
      CollectionEmbedCard(item: .starterPack(starterPack))
    }
    .buttonStyle(.plain)
  }
}
