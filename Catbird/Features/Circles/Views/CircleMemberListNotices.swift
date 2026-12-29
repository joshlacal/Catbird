import CatbirdMLSCore
import Petrel
import SwiftUI

/// Everything about an encrypted Circle's member list that waits for its
/// owner, shown above the member rows.
struct CircleMemberListNotices: View {
  let viewModel: CircleManagementViewModel
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let onCheckList: () -> Void
  let onReload: () -> Void
  let onReplaceKey: () -> Void
  let onAdd: (DID) -> Void
  let onRemoveFromServerList: (DID) -> Void
  let onRestore: (DID) -> Void
  let onRemove: (DID) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isBusy: Bool { viewModel.state == .submitting }

  var body: some View {
    Group {
      if viewModel.rosterToConfirm != nil {
        if isBusy {
          // Storing the answer takes many requests; the state row is off screen.
          HStack(spacing: Space.md) {
            ProgressView()
            Text("Updating Circle...")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .padding(Space.md)
          .frame(maxWidth: .infinity, alignment: .leading)
          .catbirdCard(.notice(.info))
          .accessibilityElement(children: .combine)
        } else {
          CatbirdNotice(
            tone: .warning, title: Text(CircleMemberListCopy.confirmNeededTitle),
            message: Text(CircleMemberListCopy.confirmNeeded),
            actionTitle: Text(CircleMemberListCopy.checkList), action: onCheckList
          )
          .accessibilityIdentifier("circleManagement.confirmNeeded")
        }
      }
      if viewModel.isMemberListUnverifiable {
        CatbirdNotice(
          tone: .warning, message: Text(CircleMemberListCopy.unverifiable),
          actionTitle: Text(CircleMemberListCopy.tryAgain), action: onReload
        )
        .accessibilityIdentifier("circleManagement.unverifiable")
      }
      if viewModel.asksForNewKey {
        CatbirdNotice(
          tone: .warning, title: Text(CircleMemberListCopy.rekeyTitle),
          message: Text(CircleMemberListCopy.rekey),
          actionTitle: Text(CircleMemberListCopy.rekeyNow), action: onReplaceKey
        )
        .accessibilityIdentifier("circleManagement.rekey")
      }
      ForEach(viewModel.accountsNotAdded, id: \.did) { account in
        if let did = try? DID(didString: account.did) {
          CircleAccountNotice(
            did: did, profile: profiles[account.did],
            title: CircleMemberListCopy.notAddedTitle,
            message: notAddedMessage(account),
            primaryTitle: CircleMemberListCopy.removeFromServerList,
            primaryAction: { onRemoveFromServerList(did) },
            secondaryTitle: account.previouslyRemoved ? CircleMemberListCopy.addBack : CircleMemberListCopy.addToCircle,
            secondaryAction: { onAdd(did) }
          )
          .accessibilityIdentifier("circleManagement.notAdded")
        }
      }
      ForEach(viewModel.missingMembers, id: \.self) { did in
        CircleAccountNotice(
          did: did, profile: profiles[did.didString()],
          title: CircleMemberListCopy.missingTitle(name: name(of: did.didString())),
          message: CircleMemberListCopy.missing,
          primaryTitle: CircleMemberListCopy.restore,
          primaryAction: { onRestore(did) },
          secondaryTitle: CircleMemberListCopy.remove,
          secondaryAction: { onRemove(did) }
        )
        .accessibilityIdentifier("circleManagement.missing")
      }
    }
    .disabled(isBusy)
    .listRowInsets(EdgeInsets())
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
  }

  private func name(of did: String) -> String {
    profiles[did].map { "@\($0.handle)" } ?? did
  }

  private func notAddedMessage(_ account: CircleUnapprovedAccount) -> String {
    let name = name(of: account.did)
    guard account.previouslyRemoved else { return CircleMemberListCopy.notAdded(name: name) }
    guard let removedAt = account.removedAt,
      let date = ATProtocolDate(iso8601String: removedAt)?.date
    else { return CircleMemberListCopy.removedEarlier(name: name) }
    return CircleMemberListCopy.removedEarlier(
      name: name, date: date.formatted(.dateTime.day().month(.wide)))
  }
}

/// What stands in for the member rows while there are none.
struct CircleNoMembersRow: View {
  let viewModel: CircleManagementViewModel

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if viewModel.isLoadingMembers {
      ProgressView()
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Loading")
    } else if viewModel.membersAreKnown {
      Text("No additional members yet.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
  }
}

/// The member count, left out while nobody can say how many there are.
struct CircleMembersHeader: View {
  let viewModel: CircleManagementViewModel

  var body: some View {
    if viewModel.membersAreKnown || !viewModel.members.isEmpty {
      Text(
        "Members (\(viewModel.members.count)/150)",
        comment:
          "Section header showing current Circle member count out of maximum 150 — %1$lld is the current member count."
      )
    } else {
      Text("Members")
    }
  }
}

/// A notice about one account with the owner's two answers.
private struct CircleAccountNotice: View {
  let did: DID
  let profile: AppBskyActorDefs.ProfileViewDetailed?
  let title: String
  let message: String
  let primaryTitle: String
  let primaryAction: () -> Void
  let secondaryTitle: String
  let secondaryAction: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        CircleMemberAvatar(did: did, profile: profile)
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text(message)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) { buttons }
        VStack(alignment: .leading, spacing: Space.sm) { buttons }
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.warning))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder
  private var buttons: some View {
    Button(primaryTitle, action: primaryAction)
      .buttonStyle(.catbird(.primary, size: .sm))
    Button(secondaryTitle, action: secondaryAction)
      .buttonStyle(.catbird(.tonal, size: .sm))
  }
}

struct CircleMemberAvatar: View {
  let did: DID
  let profile: AppBskyActorDefs.ProfileViewDetailed?

  var body: some View {
    CatbirdAvatar(
      url: (profile?.avatar?.uriString()).flatMap { URL(string: $0) },
      displayName: profile?.displayName, handle: profile?.handle.description,
      size: AvatarSize.md, did: did.didString(), labels: profile?.labels
    )
    .accessibilityHidden(true)
  }
}

/// Avatar, name and handle of one account, or its known handle/DID until the profile loads.
struct CircleMemberIdentity: View {
  let did: DID
  let profile: AppBskyActorDefs.ProfileViewDetailed?
  var detail: String?
  var fallbackHandle: String?

  @Environment(\.catbirdTheme) private var theme

  private var primaryTitle: String {
    if let profile {
      return profile.displayName ?? "@\(profile.handle)"
    }
    if let fallbackHandle, !fallbackHandle.isEmpty {
      return fallbackHandle.hasPrefix("@") ? fallbackHandle : "@\(fallbackHandle)"
    }
    return did.didString()
  }

  var body: some View {
    HStack(spacing: Space.md) {
      CircleMemberAvatar(did: did, profile: profile)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: primaryTitle)
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(theme.text(.primary))
          .truncationMode(.middle)
        if let profile {
          Text(verbatim: "@\(profile.handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        if let detail {
          Text(detail)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.semantic(.warning))
        }
      }
    }
  }
}
