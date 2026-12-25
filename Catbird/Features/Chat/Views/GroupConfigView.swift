import CatbirdMLSCore
import SwiftUI

/// Group configuration step for creating a Catbird Group.
/// Shows group name field and participant summary.
struct GroupConfigView: View {
  enum GroupKind {
    case bluesky
    case mls
  }

  @Environment(\.catbirdTheme) private var theme
  @Binding var groupName: String
  let participants: [MLSParticipantViewModel]
  var kind: GroupKind = .mls
  var introduction: Binding<String>?
  var smartSplit: MLSGroupSmartSplitResult? = nil
  var isResolvingSmartSplit: Bool = false
  var truncatedOverflowCount: Int = 0
  var onEditSelection: (() -> Void)?

  private var defaultGroupName: String {
    switch kind {
    case .bluesky:
      return String(localized: "Group Chat", comment: "Default preview title for a new Bluesky group chat")
    case .mls:
      return MLSGroupTitleHelper.effectiveTitle(customTitle: nil, participants: participants)
    }
  }

  private var namePlaceholder: LocalizedStringKey {
    switch kind {
    case .bluesky: return "Group Name"
    case .mls: return "Group Name (optional)"
    }
  }

  private var nameFooter: LocalizedStringKey {
    switch kind {
    case .bluesky: return "Choose a name for this Bluesky group chat."
    case .mls: return "Give your secure group a name, or leave blank for a default."
    }
  }

  private var participantsFooter: LocalizedStringKey {
    switch kind {
    case .bluesky:
      return "Everyone listed will be added when this group chat is created. Group chats on Bluesky aren’t end-to-end encrypted."
    case .mls:
      if participants.isEmpty {
        return "Share the invite link after creating the group so people can join."
      }
      if let smartSplit {
        let hasDirect = !smartSplit.directNativeInvite.isEmpty
        let hasPrivateLink = !smartSplit.scopedInviteLink.isEmpty
        if hasDirect && hasPrivateLink {
          return "Direct contacts receive an encrypted invitation automatically. You’ll get a private invite link on the next step for everyone else."
        } else if hasPrivateLink {
          return "You’ll get a private invite link on the next step that only the people listed can use to join."
        }
      }
      return "Everyone listed receives an encrypted group invitation when the group is created."
    }
  }

  var body: some View {
    List {
      Section {
        groupPreview
      }

      Section {
        TextField(namePlaceholder, text: $groupName)
          .appFont(AppTextRole.body)
          .textFieldStyle(.plain)
          .autocorrectionDisabled()
      } header: {
        Text("Group Name")
      } footer: {
        Text(nameFooter)
      }

      Section {
        if kind == .mls, participants.isEmpty {
          CatbirdNotice(
            tone: .info,
            title: Text("Start Empty & Share a Link", comment: "Title in GroupConfigView for 0-member solo encrypted group creation"),
            message: Text("Catbird will create your encrypted group and generate a shareable invite link and QR code right away.", comment: "Body in GroupConfigView explaining 0-member solo encrypted group creation")
          )
        } else if kind == .mls, let smartSplit {
          smartSplitBreakdown(smartSplit)
        } else {
          SelectedParticipantsSummaryList(participants: participants)
            .padding(.vertical, Space.sm)
        }

        if truncatedOverflowCount > 0 {
          CatbirdNotice(
            tone: .warning,
            message: Text(
              "Encrypted groups hold up to 99 other members. \(truncatedOverflowCount) additional \(truncatedOverflowCount == 1 ? "person was" : "people were") omitted.",
              comment: "Notice when pre-filled member list exceeded 99-member limit"
            )
          )
        }

        if let onEditSelection {
          Button {
            onEditSelection()
          } label: {
            Label("Edit Selection", systemImage: "slider.horizontal.3")
              .appFont(AppTextRole.subheadline.weight(.semibold))
          }
        }
      } header: {
        Text("Participants (\(participants.count))", comment: "Section header showing count of selected group participants (%lld = participant count)")
      } footer: {
        Text(participantsFooter)
      }

      if let introduction { MLSOptionalGroupIntroductionSection(text: introduction) }

      if kind == .mls {
        securitySection
      }
    }
    .modifier(GroupConfigListStyle())
  }

  /// The group as the chat list will show it: a picture made of its members, and its name.
  private var groupPreview: some View {
    HStack(spacing: Space.md) {
      groupPicture
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.xs) {
        Text(groupName.isEmpty ? defaultGroupName : groupName)
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(3)

        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
          if kind == .mls {
            Image(systemName: "lock.shield.fill")
              .foregroundStyle(theme.semantic(.encryptionShield))
              .accessibilityHidden(true)
          }
          Text(previewSubtitle)
            .foregroundStyle(theme.text(.secondary))
        }
        .appFont(AppTextRole.caption)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, Space.xs)
  }

  @ViewBuilder
  private var groupPicture: some View {
    if participants.isEmpty {
      Image(systemName: "person.2.fill")
        .catbirdSymbol(.prominent)
        .foregroundStyle(theme.accentChrome)
        .frame(width: AvatarSize.xl, height: AvatarSize.xl)
        .background(theme.surface(.grouped), in: Circle())
    } else {
      MLSGroupAvatarView(participants: participants, size: AvatarSize.xl)
    }
  }

  private var previewSubtitle: String {
    switch kind {
    case .bluesky:
      return String(
        localized: "\(participants.count) members",
        comment: "Subtitle showing number of members in a group conversation"
      )
    case .mls:
      if participants.isEmpty {
        return String(
          localized: "Solo group · Shareable invite link",
          comment: "Subtitle in group preview card when creating a 0-member encrypted group"
        )
      }
      return String(
        localized: "\(participants.count) \(participants.count == 1 ? "member" : "members") · E2E Encrypted",
        comment: "Subtitle showing number of members in an end-to-end encrypted group (%lld = member count)"
      )
    }
  }

  @ViewBuilder
  private func smartSplitBreakdown(_ split: MLSGroupSmartSplitResult) -> some View {
    let byID = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })

    if isResolvingSmartSplit {
      HStack(spacing: Space.sm) {
        ProgressView()
          .controlSize(.small)
        Text("Checking encrypted chat and privacy settings…", comment: "Loading status while running Smart Split in GroupConfigView")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      }
      .padding(.vertical, Space.xs)
    } else {
      VStack(alignment: .leading, spacing: Space.md) {
        if !split.directNativeInvite.isEmpty {
          bucketList(
            title: String(localized: "Direct Encrypted Invite (\(split.directNativeInvite.count))", comment: "Smart Split bucket title for directly invited capable contacts"),
            badge: ("Direct", .success),
            dids: split.directNativeInvite,
            byID: byID,
            mutedSubtitle: nil
          )
        }
        if !split.scopedInviteLink.isEmpty {
          bucketList(
            title: String(localized: "Invite via Private Link (\(split.scopedInviteLink.count))", comment: "Smart Split bucket title for contacts routed to a private invite link"),
            badge: (String(localized: "Private Link", comment: "Badge for contacts invited via a private invite link"), .accent),
            dids: split.scopedInviteLink,
            byID: byID,
            mutedSubtitle: nil
          )
        }
        if !split.excludedAllowIncomingNone.isEmpty {
          bucketList(
            title: String(localized: "Not Accepting Invites (\(split.excludedAllowIncomingNone.count))", comment: "Smart Split bucket title for contacts with allowIncoming == none"),
            badge: ("Excluded", .neutral),
            dids: split.excludedAllowIncomingNone,
            byID: byID,
            mutedSubtitle: String(localized: "Not accepting encrypted group invites", comment: "Explanation for excluded allowIncoming == none contact")
          )
        }
        if !split.excludedBlocked.isEmpty {
          bucketList(
            title: String(localized: "Blocked (\(split.excludedBlocked.count))", comment: "Smart Split bucket title for blocked contacts"),
            badge: ("Blocked", .danger),
            dids: split.excludedBlocked,
            byID: byID,
            mutedSubtitle: String(localized: "Blocked", comment: "Label for blocked contact")
          )
        }
      }
      .padding(.vertical, Space.xs)
    }
  }

  private func bucketList(
    title: String,
    badge: (String, CatbirdTone),
    dids: [String],
    byID: [String: MLSParticipantViewModel],
    mutedSubtitle: String?
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
        Spacer()
        CatbirdBadge(Text(verbatim: badge.0), tone: badge.1)
      }

      ForEach(dids, id: \.self) { did in
        let profile = byID[did]
        HStack(spacing: Space.sm) {
          CatbirdAvatar(
            url: profile?.avatarURL,
            displayName: profile?.displayName,
            handle: profile?.handle,
            size: AvatarSize.xs,
            did: did
          )
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(verbatim: profile?.displayName ?? profile.map { "@\($0.handle)" } ?? did)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(mutedSubtitle == nil ? theme.text(.primary) : theme.text(.secondary))
              .lineLimit(1)
            if let mutedSubtitle {
              Text(mutedSubtitle)
                .appFont(AppTextRole.caption2)
                .foregroundStyle(theme.text(.tertiary))
            }
          }
          Spacer()
        }
      }
    }
  }

  private var securitySection: some View {
    Section {
      detailRow(
        icon: "lock.shield.fill",
        title: "End-to-End Encrypted",
        detail: "Only members of this group can read messages"
      )
      detailRow(
        icon: "key.fill",
        title: "Forward Secrecy",
        detail: "Encryption keys update automatically"
      )
      detailRow(
        icon: "checkmark.seal.fill",
        title: "Verified Accounts",
        detail: "Linked to each member’s Bluesky identity"
      )
    } header: {
      Text("Security")
    }
  }

  @ViewBuilder
  private func detailRow(icon: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: icon)
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(theme.semantic(.encryptionShield))
        .frame(width: Space.xxl)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.callout)
          .foregroundStyle(theme.text(.primary))
        Text(detail)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      Spacer()
    }
  }
}

private struct GroupConfigListStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.listStyle(.insetGrouped)
    #else
    content.listStyle(.inset)
    #endif
  }
}
