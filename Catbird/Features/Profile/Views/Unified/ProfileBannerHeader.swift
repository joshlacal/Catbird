//
//  ProfileBannerHeader.swift
//  Catbird
//
//  The profile screen's stretchy banner: image (or gradient fallback),
//  concentric-corner clip, and flexible-header pull-to-zoom.
//

import NukeUI
import Petrel
import SwiftUI

/// The banner at the top of a profile screen.
///
/// Owns its full treatment: the image is pinned to the proposed frame and
/// cropped, and the concentric clip is applied inside the flexible-header
/// modifier so the mask stretches and stays pinned during pull-to-zoom.
///
/// Pass the profile's DID and labels so the moderation policy can decide the
/// banner. A banner the policy blurs renders a neutral placeholder and is never
/// downloaded.
struct ProfileBannerHeader: View {
  let bannerURL: URL?
  let did: String?
  let labels: [ComAtprotoLabelDefs.Label]?

  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.displayScale) private var displayScale
  @Environment(\.catbirdTheme) private var theme

  init(bannerURL: URL?, did: String? = nil, labels: [ComAtprotoLabelDefs.Label]? = nil) {
    self.bannerURL = bannerURL
    self.did = did
    self.labels = labels
  }

  var body: some View {
    let isConcealed = moderationPolicy.concealsBanner(did: did, labels: labels)
    bannerImage(isConcealed: isConcealed)
      .contentShape(Rectangle())
      .accessibilityLabel(
        isConcealed
          ? Text("Profile banner hidden", comment: "Accessibility label when moderation hides a profile banner.")
          : Text("Profile banner", comment: "Accessibility label for a user's profile banner image.")
      )
      .modifier(ConcentricBannerClip())
      .flexibleHeaderContent()
  }

  @ViewBuilder
  private func bannerImage(isConcealed: Bool) -> some View {
    ZStack(alignment: .center) {
      if isConcealed {
        concealedPlaceholder
      } else if let bannerURL {
        LazyImage(request: ImageRequestFactory.image(bannerURL, pointSize: CGSize(width: 800, height: 200), scale: displayScale)) { state in
          if let image = state.image {
            Color.clear
              .overlay {
                image
                  .resizable()
                  .aspectRatio(contentMode: .fill)
              }
              .overlay {
                theme.bannerScrimGradient
              }
              .clipped()
          } else {
            ProfileBannerFallback()
          }
        }
      } else {
        ProfileBannerFallback()
      }
    }
    .clipped()
  }

  /// Shown in place of a banner the moderation policy blurs.
  private var concealedPlaceholder: some View {
    Rectangle()
      .fill(theme.surface(.elevated))
      .overlay {
        Image(systemName: "eye.slash.fill")
          .appFont(AppTextRole.title2)
          .foregroundStyle(theme.text(.tertiary))
      }
  }
}

/// Stands in for a banner that is missing, still loading or failed to load: a quiet tint of the
/// accent, so it never looks like a picture someone chose. Opaque, because the drawer is not.
struct ProfileBannerFallback: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    theme.surface(.canvas)
      .overlay { theme.bannerFallbackTint }
  }
}
