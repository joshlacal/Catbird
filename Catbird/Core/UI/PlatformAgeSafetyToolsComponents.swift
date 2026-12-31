import SwiftUI

struct PlatformAgeSafetyLookupSection: View {
  @Environment(\.catbirdTheme) private var theme
  @Binding var input: String
  let isBusy: Bool
  let isLookingUp: Bool
  let onLookup: () -> Void

  private var isEmpty: Bool {
    input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      VStack(spacing: Space.md) {
        targetInputField
        Button("Find Account or Post", action: onLookup)
          .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: isLookingUp))
          .disabled(isBusy || isEmpty)
      }
      .padding(Space.lg)
      .catbirdCard(.panel)

      Text("Look up a specific account or post to report, block, or mute. Its content will not be displayed.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.xs)
    }
  }

  @ViewBuilder
  private var targetInputField: some View {
    let prompt = String(
      localized: "Handle, profile link, or post link",
      comment: "Placeholder for safety tools account or post lookup input."
    )
    #if os(iOS)
      CatbirdTextField(
        text: $input,
        prompt: prompt,
        isDisabled: isBusy,
        autocorrectionDisabled: true,
        shape: .rounded(.lg),
        autocapitalization: .never,
        submitLabel: .search,
        onSubmit: onLookup
      )
    #else
      CatbirdTextField(
        text: $input,
        prompt: prompt,
        isDisabled: isBusy,
        autocorrectionDisabled: true,
        shape: .rounded(.lg),
        submitLabel: .search,
        onSubmit: onLookup
      )
    #endif
  }
}

struct PlatformAgeSafetyIdentityCard: View {
  @Environment(\.catbirdTheme) private var theme
  let did: String
  let hasPostReference: Bool
  let isCopied: Bool
  let onCopy: () -> Void

  private var scopeCaption: String {
    if isCopied {
      return String(
        localized: "Identifier copied to clipboard",
        comment: "Brief confirmation shown after copying a resolved DID in safety tools."
      )
    }
    if hasPostReference {
      return String(
        localized: "Post reference ready for reporting",
        comment: "Status caption indicating a post reference is attached for safety reporting."
      )
    }
    return String(
      localized: "Account only · no post attached",
      comment: "Status caption indicating only the account identity is resolved without a post."
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        Image(systemName: "person.crop.circle")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.text(.primary))
          .accessibilityHidden(true)
        Text(
          "Account identifier ready · Content hidden",
          comment: "Heading for the account identifier card in safety tools; content is not displayed."
        )
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      }

      Button(action: onCopy) {
        HStack(spacing: Space.sm) {
          Text(verbatim: did)
            .appFont(AppTextRole.footnote.monospaced())
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
            .catbirdSymbol(.compact)
            .foregroundStyle(isCopied ? theme.semantic(.success) : theme.text(.secondary))
            .catbirdSymbolReplace()
            .accessibilityHidden(true)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .frame(minHeight: ControlHeight.minHitTarget)
        .background(theme.surface(.card), in: Radius.sm.shape)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Copy identifier")
      .accessibilityValue(did)
      .accessibilityHint("Copies the resolved account identifier to the clipboard.")

      Text(scopeCaption)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
    .catbirdAnimation(MotionIntent.instant, value: isCopied)
  }
}

struct PlatformAgeSafetyActionsSection: View {
  let hasPostReference: Bool
  let isSelfTarget: Bool
  let isMuted: Bool
  let isBlocked: Bool
  let isBusy: Bool
  let isMuting: Bool
  let isBlocking: Bool
  let onReportPost: () -> Void
  let onReportAccount: () -> Void
  let onMute: () -> Void
  let onBlock: () -> Void

  var body: some View {
    VStack(spacing: Space.md) {
      if hasPostReference {
        Button(action: onReportPost) {
          Label("Report Post", systemImage: "flag")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(isBusy)
      }

      Button(action: onReportAccount) {
        Label("Report Account", systemImage: "exclamationmark.shield")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
      .disabled(isBusy)

      Button(action: onMute) {
        Label {
          Text(isMuted ? "Account Muted" : "Mute Account")
        } icon: {
          Image(systemName: isMuted ? "checkmark.circle.fill" : "speaker.slash")
            .catbirdSymbolReplace()
        }
      }
      .buttonStyle(.catbird(.muted, size: .md, fullWidth: true, isLoading: isMuting))
      .disabled(isSelfTarget || isMuted || isBusy)

      Button(action: onBlock) {
        Label {
          Text(isBlocked ? "Account Blocked" : "Block Account")
        } icon: {
          Image(systemName: isBlocked ? "checkmark.circle.fill" : "hand.raised")
            .catbirdSymbolReplace()
        }
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: isBlocking))
      .disabled(isSelfTarget || isBlocked || isBusy)
    }
    .catbirdAnimation(MotionIntent.instant, value: isMuted)
    .catbirdAnimation(MotionIntent.instant, value: isBlocked)
  }
}

struct SafetySheetInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
