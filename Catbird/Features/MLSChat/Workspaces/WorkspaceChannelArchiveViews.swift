import CatbirdMLSCore
import SwiftUI

// MARK: - Wave 3 History Visibility Picker (`shared` / `rollingDays` / `fromJoin`)

/// Three-mode Partridge v2 channel history visibility picker (`shared`, `rollingDays`, `fromJoin`)
/// used in channel creation, workspace creation, and `WorkspaceSettingsView`.
struct WorkspaceChannelHistoryVisibilityPicker: View {
  @Environment(\.catbirdTheme) private var theme

  let title: LocalizedStringKey
  let selection: ChannelHistoryVisibilityDto
  var identifierPrefix: String = "workspaces.historyVisibility"
  let onChange: (ChannelHistoryVisibilityDto) -> Void

  @State private var rememberedRollingDays: UInt32

  init(
    title: LocalizedStringKey = "History Visibility",
    selection: ChannelHistoryVisibilityDto,
    identifierPrefix: String = "workspaces.historyVisibility",
    onChange: @escaping (ChannelHistoryVisibilityDto) -> Void
  ) {
    self.title = title
    self.selection = selection
    self.identifierPrefix = identifierPrefix
    self.onChange = onChange
    self._rememberedRollingDays = State(
      initialValue: selection.rollingDaysCount ?? WorkspaceHistoryVisibilityPresentation.defaultRollingDays
    )
  }

  private var selectedKind: WorkspaceHistoryVisibilityKind {
    WorkspaceHistoryVisibilityPresentation.kind(for: selection)
  }

  private var activeRollingDays: UInt32 {
    selection.rollingDaysCount ?? rememberedRollingDays
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Picker(
        selection: Binding(
          get: { selectedKind },
          set: { nextKind in
            guard nextKind != selectedKind else { return }
            let nextVisibility = WorkspaceHistoryVisibilityPresentation.visibility(
              for: nextKind,
              rollingDays: rememberedRollingDays
            )
            onChange(nextVisibility)
          }
        )
      ) {
        ForEach(WorkspaceHistoryVisibilityKind.allCases) { kind in
          Text(verbatim: kind.title).tag(kind)
        }
      } label: {
        Text(title)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
      }
      .accessibilityIdentifier("\(identifierPrefix).picker")

      if selectedKind == .rollingDays {
        rollingDaysControls
      }

      Text(verbatim: WorkspaceHistoryVisibilityPresentation.detail(for: selection))
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))

      Text(
        "You can’t change this after the channel is created.",
        comment: "Note under the channel history picker, which only appears while creating a channel."
      )
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.text(.secondary))
    }
    .onChange(of: selection) { _, updated in
      if let days = updated.rollingDaysCount {
        rememberedRollingDays = WorkspaceHistoryVisibilityPresentation.clampedRollingDays(days)
      }
    }
  }

  private var rollingDaysControls: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.xs) {
          ForEach(WorkspaceHistoryVisibilityPresentation.rollingDayPresets, id: \.self) { preset in
            CatbirdChip(
              title: Text("\(preset)d", comment: "Rolling channel history day preset chip."),
              isSelected: activeRollingDays == preset,
              size: .sm
            ) {
              rememberedRollingDays = preset
              onChange(.rollingDays(rollingDays: preset))
            }
            .accessibilityIdentifier("\(identifierPrefix).rollingPreset.\(preset)")
          }
        }
      }

      Stepper(
        value: Binding(
          get: { Int(activeRollingDays) },
          set: { nextValue in
            let clamped = WorkspaceHistoryVisibilityPresentation.clampedRollingDays(UInt32(max(1, nextValue)))
            rememberedRollingDays = clamped
            onChange(.rollingDays(rollingDays: clamped))
          }
        ),
        in: Int(
          WorkspaceHistoryVisibilityPresentation.minRollingDays)...Int(
            WorkspaceHistoryVisibilityPresentation.maxRollingDays)
      ) {
        Text(
          "Window: \(activeRollingDays) \(activeRollingDays == 1 ? "day" : "days")",
          comment: "Stepper label for custom rolling-days channel history window."
        )
        .appFont(AppTextRole.footnote.monospacedDigits())
        .foregroundStyle(theme.text(.primary))
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .accessibilityIdentifier("\(identifierPrefix).rollingStepper")
    }
  }
}

// MARK: - Wave 3 Scrollback Source & History Visibility Badges

struct WorkspaceChannelScrollbackSourceBadge: View {
  let presentation: WorkspaceScrollbackSourcePresentation

  var body: some View {
    CatbirdBadge(
      Text(verbatim: presentation.badgeText),
      systemImage: presentation.systemImage,
      tone: presentation.tone
    )
    .accessibilityLabel(Text(verbatim: "\(presentation.badgeText). \(presentation.detailMessage)"))
    .accessibilityIdentifier("workspaces.channel.scrollbackSourceBadge")
  }
}

struct WorkspaceChannelHistoryBadge: View {
  let visibility: ChannelHistoryVisibilityDto

  var body: some View {
    CatbirdBadge(
      Text(verbatim: WorkspaceHistoryVisibilityPresentation.label(for: visibility)),
      systemImage: WorkspaceHistoryVisibilityPresentation.systemImage(for: visibility),
      tone: .neutral
    )
    .accessibilityIdentifier("workspaces.channel.historyVisibilityBadge")
  }
}

struct WorkspaceChannelArchiveMetadataStrip: View {
  let visibility: ChannelHistoryVisibilityDto
  let eraState: ChannelEraStateDto?
  let scrollbackPresentation: WorkspaceScrollbackSourcePresentation?

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.xs) {
        WorkspaceChannelHistoryBadge(visibility: visibility)

        if let eraState {
          CatbirdBadge(
            Text("Era \(eraState.eraId)", comment: "Partridge v2 channel archive era number badge."),
            systemImage: "archivebox",
            tone: eraState.eraArchiveUnavailable ? .warning : .neutral
          )
          .accessibilityIdentifier("workspaces.channel.eraBadge")
        }

        if let scrollbackPresentation {
          WorkspaceChannelScrollbackSourceBadge(presentation: scrollbackPresentation)
        }
      }
    }
  }
}

struct WorkspaceChannelOd1cAdminControls: View {
  let channel: ChannelRecordDto
  let isOd1cEnabled: Bool
  let isBusy: Bool
  let onVerifyBinding: () -> Void
  let onStripStaticInviteSecret: () -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      Button(action: onVerifyBinding) {
        Label(
          isOd1cEnabled ? "Re-verify Binding" : "Verify Binding",
          systemImage: "checkmark.shield"
        )
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .frame(minHeight: ControlHeight.minHitTarget)
      .disabled(isBusy)
      .accessibilityIdentifier("workspaces.settings.verifyBinding.\(channel.rkey)")

      if channel.inviteSecret != nil {
        Button(action: onStripStaticInviteSecret) {
          Label("Strip Static Secret", systemImage: "key.slash")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .frame(minHeight: ControlHeight.minHitTarget)
        .disabled(isBusy)
        .accessibilityIdentifier("workspaces.settings.stripSecret.\(channel.rkey)")
      }
    }
  }
}

struct WorkspaceChannelOutageNotice: View {
  let outageState: ChannelAuthOutageState

  var body: some View {
    if let presentation = WorkspaceOd1cOutagePresentation.evaluate(outageState) {
      CatbirdNotice(
        tone: presentation.tone,
        title: Text(verbatim: presentation.title),
        message: Text(verbatim: presentation.message)
      )
      .accessibilityIdentifier(
        presentation.isPolicyBStaleAllow
          ? "workspaces.channel.od1cStaleAllowNotice"
          : "workspaces.channel.od1cRateLimitNotice"
      )
    }
  }
}
