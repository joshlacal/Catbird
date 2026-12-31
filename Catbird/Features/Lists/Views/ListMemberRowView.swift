import Accessibility
import Petrel
import SwiftUI

struct ListMemberRowView: View {
  let member: AppBskyActorDefs.ProfileView
  let displayName: String
  let isOptedOut: Bool
  let isOwnList: Bool
  let onOpenProfile: () -> Void
  let onRemove: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif
  @State private var isHovered = false
  @State private var isRemoveHovered = false

  private var showsTrailingRemoveButton: Bool {
    guard isOwnList else { return false }
    #if os(macOS)
      return true
    #else
      return horizontalSizeClass == .regular || isHovered
    #endif
  }

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Button(action: onOpenProfile) {
        memberIdentity
      }
      .buttonStyle(.plain)
      .accessibilityHint(Text("Opens profile", comment: "Accessibility hint on a list member row."))

      if showsTrailingRemoveButton {
        Button(action: onRemove) {
          Image(systemName: "minus.circle")
            .appFont(AppTextRole.body)
            .foregroundStyle(isRemoveHovered ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isRemoveHovered = $0 }
        .help(Text("Remove from List", comment: "Tooltip for trailing button that removes a member from a list."))
        .accessibilityLabel(
          Text(
            "Remove \(displayName) from list",
            comment: """
              Accessibility label for trailing button that removes a member from a list \
              — %1$@ is the member's name or handle.
              """
          )
        )
      }

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .accessibilityHidden(true)
    }
    .padding(.vertical, Space.xs)
    .onHover { isHovered = $0 }
    .modifier(
      ListMemberRowActionsModifier(
        isOwnList: isOwnList,
        onOpenProfile: onOpenProfile,
        onRemove: onRemove
      )
    )
  }

  private var memberIdentity: some View {
    HStack(alignment: .center, spacing: Space.md) {
      AsyncProfileImage(
        url: member.finalAvatarURL(),
        displayName: member.displayName,
        handle: member.handle.description,
        size: ControlHeight.minHitTarget,
        did: member.did.didString(),
        labels: member.labels
      )
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(displayName)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(member.handle.description)")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)

        if isOptedOut {
          CatbirdBadge("Opted Out", systemImage: "person.crop.circle.badge.minus", tone: .warning)
        }

        if let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty {
          Text(bio)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(2)
            .padding(.top, Space.hairline)
        }
      }

      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
  }
}

private struct ListMemberRowActionsModifier: ViewModifier {
  let isOwnList: Bool
  let onOpenProfile: () -> Void
  let onRemove: () -> Void

  func body(content: Content) -> some View {
    if isOwnList {
      content
        .contextMenu {
          Button(action: onOpenProfile) {
            Label("View Profile", systemImage: "person")
          }
          Divider()
          Button(role: .destructive, action: onRemove) {
            Label("Remove from List", systemImage: "person.badge.minus")
          }
        }
        .accessibilityAction(
          named: Text(
            "Remove from List",
            comment: "Accessibility action on a list member row to remove them from the list."
          )
        ) {
          onRemove()
        }
    } else {
      content
    }
  }
}

struct ListMemberRemovalUndoOverlayModifier: ViewModifier {
  let viewModel: ListDetailViewModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottom) {
        if let pendingRemoval = viewModel.pendingRemoval {
          ListMemberRemovalUndoBanner(
            handle: pendingRemoval.member.handle.description,
            onUndo: {
              Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
                viewModel.undoPendingRemoval()
              }
            }
          )
          .padding(.horizontal, Space.screenMargin)
          .padding(.bottom, Space.lg)
          .catbirdTransition(.move(edge: .bottom).combined(with: .opacity))
          .id(pendingRemoval.id)
        }
      }
      .catbirdAnimation(MotionIntent.enter, value: viewModel.pendingRemoval?.id)
      .onChange(of: viewModel.pendingRemoval?.id) { _, _ in
        guard let pending = viewModel.pendingRemoval else { return }
        let announcement = String(
          localized: "Removed @\(pending.member.handle.description) from list. Undo available.",
          comment: "VoiceOver announcement after removing a member from a list when Undo is available."
        )
        AccessibilityNotification.Announcement(announcement).post()
      }
      .onDisappear {
        viewModel.flushPendingRemoval()
      }
  }
}

struct ListMemberRemovalUndoBanner: View {
  let handle: String
  let onUndo: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    HStack(spacing: Space.lg) {
      Text(
        "Removed @\(handle) from list",
        comment: "Banner message shown after removing a member from a list — %1$@ is the member's handle."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.primary))
      .lineLimit(2)
      .multilineTextAlignment(.leading)

      Button(action: onUndo) {
        Text("Undo", comment: "Action button to undo removing a member from a list.")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
    .catbirdGlass(.regular, in: Radius.md.shape, interactive: true)
    .catbirdElevation(.floating)
    .accessibilityElement(children: .contain)
  }
}
