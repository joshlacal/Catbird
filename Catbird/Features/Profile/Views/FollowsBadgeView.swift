//
//  FollowsBadgeView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/2/25.
//

import SwiftUI

struct FollowsBadgeView: View {
  var body: some View {
    ProfileMicroBadge(
      Text("Follows you", comment: "Badge shown on a profile when that account follows the signed-in user.")
    )
  }
}

#if DEBUG
#Preview("FollowsBadgeView") {
  FollowsBadgeView()
    .padding()
    .previewWithMockEnvironment()
}
#endif
