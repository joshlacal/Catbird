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
    case .bluesky: return "Everyone listed will be added when this group chat is created. Group chats on Bluesky aren’t end-to-end encrypted."
    case .mls: return "Everyone listed receives a separate group invitation when the group is created."
    }
  }

  var body: some View {
    List {
      Section {
        groupPreviewCard
          .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
      }

      Section {
        TextField(namePlaceholder, text: $groupName)
          .designBody()
          .textFieldStyle(.plain)
          .autocorrectionDisabled()
      } header: {
        Label("Group Name", systemImage: "text.bubble")
          .designCaption()
      } footer: {
        Text(nameFooter)
          .designCaption()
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
            .padding(.vertical, DesignTokens.Spacing.sm)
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
          .designCaption()
      } footer: {
        Text(participantsFooter)
          .designCaption()
      }

      if let introduction { MLSOptionalGroupIntroductionSection(text: introduction) }

      if kind == .mls {
        securitySection
      }
    }
    #if os(iOS)
    .listStyle(.insetGrouped)
    #else
    .listStyle(.inset)
    #endif
  }

  @ViewBuilder
  private var groupPreviewCard: some View {
    HStack(spacing: DesignTokens.Spacing.base) {
      ZStack {
        Circle()
          .fill(Color.accentColor.opacity(0.2))
          .frame(width: 56, height: 56)
        Image(systemName: "person.3.fill")
          .font(.system(size: 24))
          .foregroundColor(.accentColor)
      }

      VStack(alignment: .leading, spacing: 4) {
        Text(groupName.isEmpty ? defaultGroupName : groupName)
          .appFont(AppTextRole.title3)
          .fontWeight(.semibold)
          .lineLimit(1)

        HStack(spacing: 4) {
          Image(systemName: kind == .mls ? "lock.shield.fill" : "person.3.fill")
            .font(.system(size: 12))
            .foregroundColor(kind == .mls ? .green : .accentColor)
          Text(previewSubtitle)
            .designCaption()
            .foregroundColor(.secondary)
        }
      }

      Spacer()
    }
    .padding()
    .background(Color.secondary.opacity(0.05))
    .cornerRadius(DesignTokens.Size.radiusMD)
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
            title: String(localized: "Invite via Scoped Link (\(split.scopedInviteLink.count))", comment: "Smart Split bucket title for contacts routed to a scoped invite link"),
            badge: ("Scoped Link", .accent),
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
      detailRow(icon: "lock.shield.fill", title: "MLS Protocol", detail: "RFC 9420 standard", iconColor: .green)
      detailRow(icon: "key.fill", title: "Forward Secrecy", detail: "Unique keys per message", iconColor: .green)
      detailRow(icon: "checkmark.seal.fill", title: "Verified Identity", detail: "AT Protocol DIDs", iconColor: .green)
    } header: {
      Label("Security", systemImage: "checkmark.shield")
        .designCaption()
    }
  }

  @ViewBuilder
  private func detailRow(icon: String, title: LocalizedStringKey, detail: LocalizedStringKey, iconColor: Color) -> some View {
    HStack(spacing: DesignTokens.Spacing.sm) {
      Image(systemName: icon)
        .font(.system(size: DesignTokens.Size.iconMD))
        .foregroundColor(iconColor)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).designCallout()
        Text(detail).designCaption().foregroundColor(.secondary)
      }
      Spacer()
    }
  }
}
