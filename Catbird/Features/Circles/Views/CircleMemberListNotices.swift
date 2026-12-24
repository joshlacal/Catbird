import CatbirdMLSCore
import Petrel
import PetrelCatbird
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

  private var isBusy: Bool { viewModel.state == .submitting }

  var body: some View {
    Group {
      if viewModel.rosterToConfirm != nil {
        CatbirdNotice(
          tone: .warning, title: Text(CircleMemberListCopy.confirmNeededTitle),
          message: Text(CircleMemberListCopy.confirmNeeded),
          actionTitle: Text(CircleMemberListCopy.checkList), action: onCheckList
        )
        .accessibilityIdentifier("circleManagement.confirmNeeded")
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

/// Avatar, name and handle of one account, or its DID until the profile loads.
struct CircleMemberIdentity: View {
  let did: DID
  let profile: AppBskyActorDefs.ProfileViewDetailed?
  var detail: String?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.md) {
      CircleMemberAvatar(did: did, profile: profile)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: profile.map { $0.displayName ?? "@\($0.handle)" } ?? did.didString())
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
