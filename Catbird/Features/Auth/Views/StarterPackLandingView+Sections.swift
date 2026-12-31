import Foundation
import Petrel
import SwiftUI

extension StarterPackLandingView {
  func editorialHeader(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let decoded = pack.record.decoded(AppBskyGraphStarterpack.self)
    let packName = decoded?.name
    let packDesc = decoded?.description
    let creatorAvatarURL = pack.creator.avatar.flatMap { URL(string: $0.uriString()) }

    return VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        CatbirdAvatar(
          url: creatorAvatarURL,
          displayName: pack.creator.displayName,
          handle: pack.creator.handle.description,
          size: AvatarSize.xs,
          shape: .circle,
          did: pack.creator.did.didString()
        )

        if let displayName = pack.creator.displayName, !displayName.isEmpty {
          Text(
            "Curated by \(displayName)",
            comment: "Attribution showing who created the starter pack. Placeholder is the creator's display name."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
        } else {
          Text(
            "Curated by @\(pack.creator.handle.description)",
            comment:
              "Attribution showing who created the starter pack when only their handle is available. Placeholder is the creator's handle."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
        }
      }

      Group {
        if let packName, !packName.isEmpty {
          Text(packName)
        } else {
          Text("Starter Pack", comment: "Fallback title when a starter pack has no custom name.")
        }
      }
      .appFont(AppTextRole.title1, weight: .bold)
      .foregroundStyle(theme.text(.primary))
      .multilineTextAlignment(.leading)

      if let description = packDesc, !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
      }
    }
  }

  func summaryStrip(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let peopleValue: String = {
      if case .unavailable = memberCuration.loadStatus {
        return "—"
      }
      return memberCuration.totalMemberCount.formatted(.number)
    }()

    return VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      HStack(spacing: 0) {
        summaryStatColumn(
          value: peopleValue,
          label: Text("People", comment: "Stat label below the member count in a starter pack.")
        )

        if let feeds = pack.feeds, !feeds.isEmpty {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.x3l)
          summaryStatColumn(
            value: feeds.count.formatted(.number),
            label: Text("Feeds", comment: "Stat label below the custom feed count in a starter pack.")
          )
        }

        if let joinedCount = pack.joinedAllTimeCount {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.x3l)
          summaryStatColumn(
            value: joinedCount.formatted(.number.notation(.compactName)),
            label: Text("Joined", comment: "Stat label below the count of users who joined via this starter pack.")
          )
        }
      }
      .padding(.vertical, Space.md)

      CatbirdHairline(extent: .fullWidth)
    }
  }

  private func summaryStatColumn(value: String, label: Text) -> some View {
    VStack(spacing: Space.xs) {
      Text(value)
        .appFont(AppTextRole.title2, weight: .bold, monospacedDigits: true)
        .foregroundStyle(theme.text(.primary))
      label
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.sm)
  }

  private func selectionHeader(
    _ title: LocalizedStringKey,
    actionTitle: LocalizedStringKey,
    action: @escaping () -> Void
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      CatbirdSectionHeader(title, actionTitle: actionTitle, action: action)
      VStack(alignment: .leading, spacing: Space.xs) {
        CatbirdSectionHeader(title)
        CatbirdSectionHeaderAction(title: Text(actionTitle), action: action)
      }
    }
  }

  var membersSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      selectionHeader(
        "Included Accounts",
        actionTitle: memberCuration.isAllSelected ? "Clear" : "Select All"
      ) {
        toggleAllMembers()
      }

      LazyVStack(spacing: 0) {
        ForEach(Array(memberCuration.loadedMembers.enumerated()), id: \.element.uri) { index, item in
          memberRow(item.subject)
          if index < memberCuration.loadedMembers.count - 1 || memberCuration.hasMorePages {
            CatbirdHairline(extent: .fullWidth)
          }
        }

        if memberCuration.hasMorePages {
          loadMoreMembersFooter
        }
      }
      .catbirdCard(.embed, radius: .lg)
      .catbirdElevation(.raised)
    }
  }

  private var loadMoreMembersFooter: some View {
    VStack(spacing: Space.sm) {
      if let pageError = memberCuration.pageLoadError {
        Text(pageError)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.danger))
          .multilineTextAlignment(.center)
      }

      Button {
        Task {
          await loadNextMemberPage()
        }
      } label: {
        if isLoadingMoreMembers {
          HStack(spacing: Space.sm) {
            ProgressView()
            Text("Loading more accounts…", comment: "Status while fetching another page of starter pack accounts.")
          }
        } else {
          Text(loadMoreMembersButtonTitle)
        }
      }
      .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true))
      .disabled(isLoadingMoreMembers || isConfirmingSelection)
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
  }

  private var loadMoreMembersButtonTitle: String {
    if memberCuration.pageLoadError != nil {
      return String(
        localized: "Retry Loading More Accounts",
        comment: "Button retrying loading additional pages of accounts in a starter pack."
      )
    }
    let remaining = memberCuration.remainingUnloadedCount
    if remaining > 0 {
      return String(
        localized: "Load More Accounts (\(remaining) remaining)",
        comment: "Button loading more accounts in a multi-page starter pack with remaining count."
      )
    }
    return String(
      localized: "Load More Accounts",
      comment: "Button loading additional pages of accounts in a starter pack."
    )
  }

  func unavailableMembersSection(message: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Included Accounts")

      VStack(alignment: .leading, spacing: Space.md) {
        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Button {
          Task {
            await retryInitialMembersLoad()
          }
        } label: {
          if isLoadingMoreMembers {
            HStack(spacing: Space.sm) {
              ProgressView()
              Text("Loading accounts…", comment: "Status while retrying loading starter pack accounts.")
            }
          } else {
            Text("Try Again", comment: "Button retrying loading unavailable starter pack accounts.")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true))
        .disabled(isLoadingMoreMembers || isConfirmingSelection)
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdCard(.embed, radius: .lg)
      .catbirdElevation(.raised)
    }
  }

  func feedsSection(
    _ feeds: [AppBskyFeedDefs.GeneratorView],
    in pack: AppBskyGraphDefs.StarterPackView
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      selectionHeader(
        "Included Feeds",
        actionTitle: allFeedsSelected(in: pack) ? "Clear" : "Select All"
      ) {
        toggleAllFeeds(in: pack)
      }

      VStack(spacing: 0) {
        ForEach(Array(feeds.enumerated()), id: \.element.uri) { index, feed in
          feedRow(feed)
          if index < feeds.count - 1 {
            CatbirdHairline(extent: .fullWidth)
          }
        }
      }
      .catbirdCard(.embed, radius: .lg)
      .catbirdElevation(.raised)
    }
  }

  func bottomActionStack(for pack: AppBskyGraphDefs.StarterPackView) -> some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.sm) {
        Button(action: joinStarterPackAction) {
          if isConfirmingSelection {
            HStack(spacing: Space.sm) {
              ProgressView()
              Text("Preparing selection…", comment: "Status while confirming remaining starter pack accounts.")
            }
          } else {
            Text(primaryJoinButtonTitle(for: pack))
          }
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .disabled(isConfirmingSelection)

        Button(action: signinWithPackAction) {
          Text("Already have an account? Sign in")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(isConfirmingSelection)

        Button(action: signupWithoutPackAction) {
          Text("Create an account without this starter pack")
        }
        .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true))
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
    }
    .background(theme.surface(.canvas))
  }

  func unavailableView(message: String) -> some View {
    VStack(spacing: Space.xl) {
      Spacer()
      Image(systemName: "exclamationmark.triangle.fill")
        .appFont(size: 48, weight: .regular, relativeTo: .body)
        .foregroundStyle(theme.text(.secondary))

      Text("Starter Pack Unavailable")
        .appFont(AppTextRole.title2, weight: .bold)
        .foregroundStyle(theme.text(.primary))

      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.x3l)

      VStack(spacing: Space.md) {
        Button {
          Task {
            await fetchStarterPack()
          }
        } label: {
          Text("Try Again", comment: "Button retrying loading a starter pack that failed to load.")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .accessibilityIdentifier("starterPack.retry")

        Button(action: signupWithoutPackAction) {
          Text("Create an account without this starter pack")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

        Button("Back") {
          handleDismiss()
        }
        .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
      }
      .padding(.horizontal, Space.x3l)
      .padding(.top, Space.md)

      Spacer()
    }
  }
}

struct OnboardingInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

struct StarterPackLandingSheetSizingModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 620)
    #else
      content
    #endif
  }
}
