import Foundation
import NukeUI
import Petrel
import SwiftUI

extension StarterPackLandingView {
  func memberRow(_ member: AppBskyActorDefs.ProfileView) -> some View {
    let did = member.did.didString()
    let isSelected = memberCuration.isSelected(did: did)
    let isExpanded = expandedMemberDIDs.contains(did)
    let displayName = member.displayName?.isEmpty == false ? member.displayName! : member.handle.description
    let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center, spacing: Space.md) {
        memberRowHeader(member: member, did: did, displayName: displayName)
        selectionToggleButton(
          isSelected: isSelected,
          accessibilityLabel: Text(
            "Include \(displayName)", comment: "Accessibility label for toggling an account in a starter pack.")
        ) {
          toggleMemberSelection(did: did)
        }
      }

      if isExpanded, let bio, !bio.isEmpty {
        Text(bio)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.bottom, Space.xs)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  private func memberRowHeader(
    member: AppBskyActorDefs.ProfileView,
    did: String,
    displayName: String
  ) -> some View {
    let avatarURL = member.avatar.flatMap { URL(string: $0.uriString()) }
    return Button {
      toggleMemberExpansion(did: did)
    } label: {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: avatarURL,
          displayName: member.displayName,
          handle: member.handle.description,
          size: AvatarSize.md,
          shape: .circle,
          did: did
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(displayName)
            .appFont(AppTextRole.subheadline, weight: .bold)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(verbatim: "@\(member.handle.description)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  func feedRow(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
    let uri = feed.uri.uriString()
    let isSelected = !excludedFeedURIs.contains(uri)
    let isExpanded = expandedFeedURIs.contains(uri)
    let feedDescription = feed.description?.trimmingCharacters(in: .whitespacesAndNewlines)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center, spacing: Space.md) {
        feedRowHeader(feed: feed, uri: uri)
        selectionToggleButton(
          isSelected: isSelected,
          accessibilityLabel: Text(
            "Include \(feed.displayName)", comment: "Accessibility label for toggling a feed in a starter pack.")
        ) {
          toggleFeedSelection(uri: uri)
        }
      }

      if isExpanded, let feedDescription, !feedDescription.isEmpty {
        Text(feedDescription)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.bottom, Space.xs)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  private func feedRowHeader(feed: AppBskyFeedDefs.GeneratorView, uri: String) -> some View {
    let avatarURL = feed.avatar.flatMap { URL(string: $0.uriString()) }
    let creatorLabel =
      feed.creator.displayName?.isEmpty == false
      ? String(
        localized: "by \(feed.creator.displayName!)",
        comment: "Feed creator attribution in starter pack preview. Placeholder is the creator's display name.")
      : String(
        localized: "by @\(feed.creator.handle.description)",
        comment: "Feed creator attribution in starter pack preview when only handle is available.")

    return Button {
      toggleFeedExpansion(uri: uri)
    } label: {
      HStack(spacing: Space.md) {
        feedArtwork(url: avatarURL)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(feed.displayName)
            .appFont(AppTextRole.subheadline, weight: .bold)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(creatorLabel)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func feedArtwork(url: URL?) -> some View {
    if let url {
      LazyImage(
        request: ImageRequestFactory.image(
          url,
          pointSize: CGSize(width: AvatarSize.md, height: AvatarSize.md),
          scale: displayScale
        )
      ) { state in
        if let image = state.image {
          image.resizable().scaledToFill()
        } else {
          CatbirdSymbolTile(glyph: .symbol("number"), radius: .sm)
        }
      }
      .frame(width: AvatarSize.md, height: AvatarSize.md)
      .catbirdClip(.sm)
    } else {
      CatbirdSymbolTile(glyph: .symbol("number"), radius: .sm)
        .frame(width: AvatarSize.md, height: AvatarSize.md)
    }
  }

  private func selectionToggleButton(
    isSelected: Bool,
    accessibilityLabel: Text,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        .appFont(AppTextRole.title3)
        .foregroundStyle(isSelected ? theme.accentChrome : theme.border(.prominent))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(isSelected ? Text("Selected") : Text("Not selected"))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  // MARK: - Curation Toggles

  func toggleMemberSelection(did: String) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      memberCuration.toggleMember(did: did)
    }
  }

  func toggleAllMembers() {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      memberCuration.toggleAllMembers()
    }
  }

  func toggleMemberExpansion(did: String) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if expandedMemberDIDs.contains(did) {
        expandedMemberDIDs.remove(did)
      } else {
        expandedMemberDIDs.insert(did)
      }
    }
  }

  func toggleFeedSelection(uri: String) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if excludedFeedURIs.contains(uri) {
        excludedFeedURIs.remove(uri)
      } else {
        excludedFeedURIs.insert(uri)
      }
    }
  }

  func toggleAllFeeds(in pack: AppBskyGraphDefs.StarterPackView) {
    let feeds = pack.feeds ?? []
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if allFeedsSelected(in: pack) {
        for feed in feeds {
          excludedFeedURIs.insert(feed.uri.uriString())
        }
      } else {
        excludedFeedURIs.removeAll()
      }
    }
  }

  func toggleFeedExpansion(uri: String) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if expandedFeedURIs.contains(uri) {
        expandedFeedURIs.remove(uri)
      } else {
        expandedFeedURIs.insert(uri)
      }
    }
  }
}
