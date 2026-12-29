import SwiftUI

/// After a person is picked: inline protocol capability toggle on the recipient header so the user
/// can switch between Encrypted Chat (when available) and Bluesky DM without a passive spinner step.
struct ConversationKindChooserView: View {
  @Bindable var model: NewConversationKindModel
  let onChoose: (ChatConversationKind) -> Void
  let onChangePerson: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var selectedKind: ChatConversationKind = .bluesky
  @State private var userSelectedExplicitly = false

  private var effectiveSelectedKind: ChatConversationKind {
    if model.options.contains(selectedKind) {
      return selectedKind
    }
    return model.options.first ?? .bluesky
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        recipientHeaderCard
        startActionButton
        noticeSection
      }
      .padding(Space.lg)
      .catbirdMeasure(.form)
    }
    .background(theme.surface(.grouped))
    .onAppear {
      syncDefaultSelection(for: model.state)
    }
    .onChange(of: model.state) { _, newState in
      syncDefaultSelection(for: newState)
    }
  }

  // MARK: - Recipient Header & Inline Capability Toggle

  private var recipientHeaderCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.md) {
        AsyncProfileImage(
          url: model.recipient.avatarURL,
          displayName: model.recipient.displayName,
          handle: model.recipient.handle,
          size: AvatarSize.md,
          did: model.recipient.did
        )
        VStack(alignment: .leading, spacing: Space.hairline) {
          if let displayName = model.recipient.displayName, !displayName.isEmpty {
            Text(verbatim: displayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
          }
          Text(verbatim: "@\(model.recipient.handle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
        Spacer(minLength: Space.xs)
        Button("Change", action: onChangePerson)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .buttonStyle(.borderless)
          .catbirdMinHitTarget()
          .accessibilityIdentifier("newConversation.changePerson")
      }

      CatbirdHairline()

      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          protocolToggleOption(.encrypted)
          protocolToggleOption(.bluesky)
        }
        .catbirdAnimation(.instant, value: model.state)
        .catbirdAnimation(.instant, value: effectiveSelectedKind)

        Text(effectiveSelectedKind.optionDetail)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(Space.lg)
    .background(theme.surface(.elevated), in: Radius.lg.shape)
    .overlay {
      Radius.lg.shape.strokeBorder(theme.border(.subtle), lineWidth: 1)
    }
  }

  private func protocolToggleOption(_ kind: ChatConversationKind) -> some View {
    let isAvailable = model.options.contains(kind)
    let isCheckingEncrypted = kind == .encrypted && model.state == .checking
    let isSelected = effectiveSelectedKind == kind && isAvailable
    let iconColor: Color = kind.showsLock ? theme.semantic(.encryptionShield) : theme.accentChrome

    return Button {
      guard isAvailable else { return }
      userSelectedExplicitly = true
      selectedKind = kind
    } label: {
      protocolToggleLabel(
        kind: kind,
        isAvailable: isAvailable,
        isCheckingEncrypted: isCheckingEncrypted,
        isSelected: isSelected,
        iconColor: iconColor
      )
    }
    .buttonStyle(.plain)
    .disabled(!isAvailable || model.isStarting)
    .accessibilityIdentifier("newConversation.option.\(kind.rawValue)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityLabel(kind.optionTitle)
    .accessibilityValue(
      protocolOptionAccessibilityValue(
        isCheckingEncrypted: isCheckingEncrypted,
        isAvailable: isAvailable,
        isSelected: isSelected
      )
    )
  }

  private func protocolToggleLabel(
    kind: ChatConversationKind,
    isAvailable: Bool,
    isCheckingEncrypted: Bool,
    isSelected: Bool,
    iconColor: Color
  ) -> some View {
    HStack(spacing: Space.sm) {
      if isCheckingEncrypted {
        ProgressView()
          .controlSize(.mini)
          .accessibilityIdentifier("newConversation.checking")
      } else {
        Image(systemName: kind.optionSystemImage)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(isAvailable ? iconColor : theme.text(.disabled))
          .accessibilityHidden(true)
      }
      Text(kind.optionTitle)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(isAvailable ? theme.text(.primary) : theme.text(.disabled))
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity)
    .frame(minHeight: ControlHeight.minHitTarget)
    .padding(.horizontal, Space.sm)
    .background(
      isSelected ? theme.surface(.card) : theme.surface(.canvas),
      in: Radius.md.shape
    )
    .overlay {
      Radius.md.shape.strokeBorder(
        isSelected ? iconColor : theme.border(.subtle),
        lineWidth: isSelected ? 2 : 1
      )
    }
    .contentShape(Radius.md.shape)
  }

  private func protocolOptionAccessibilityValue(
    isCheckingEncrypted: Bool,
    isAvailable: Bool,
    isSelected: Bool
  ) -> Text {
    if isCheckingEncrypted {
      return Text("Checking availability", comment: "VoiceOver value while checking encrypted chat eligibility")
    }
    guard isAvailable else {
      return Text("Unavailable", comment: "VoiceOver unavailable state")
    }
    if isSelected {
      return Text("Selected", comment: "VoiceOver selected state")
    }
    return Text("Available", comment: "VoiceOver available state")
  }

  private var startActionButton: some View {
    Button {
      onChoose(effectiveSelectedKind)
    } label: {
      HStack(spacing: Space.sm) {
        Image(systemName: effectiveSelectedKind.optionSystemImage)
          .accessibilityHidden(true)
        Text(
          effectiveSelectedKind == .encrypted
            ? String(localized: "Start Encrypted Chat", comment: "Primary button to begin an encrypted MLS chat")
            : String(localized: "Start Bluesky DM", comment: "Primary button to begin a Bluesky direct message")
        )
      }
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: model.isStarting))
    .disabled(model.isStarting)
    .accessibilityIdentifier("newConversation.startAction")
  }

  @ViewBuilder
  private var noticeSection: some View {
    if let notice = model.notice {
      HStack(spacing: Space.sm) {
        Text(notice)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("newConversation.notice")
        Spacer(minLength: Space.xs)
        if model.canRetry {
          Button("Try again") {
            Task { await model.retry() }
          }
          .appFont(AppTextRole.footnote.weight(.semibold))
          .buttonStyle(.borderless)
          .catbirdMinHitTarget()
          .accessibilityIdentifier("newConversation.retry")
        }
      }
      .padding(.horizontal, Space.xs)
    }
  }

  private func syncDefaultSelection(for state: NewConversationKindState) {
    if state == .capable && !userSelectedExplicitly {
      selectedKind = .encrypted
    } else if !model.options.contains(selectedKind) {
      selectedKind = model.options.first ?? .bluesky
    }
  }
}
