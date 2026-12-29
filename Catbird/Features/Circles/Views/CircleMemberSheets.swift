import CatbirdMLSCore
import Petrel
import SwiftUI

/// The owner checks once who is in an encrypted Circle. Nobody gets a key or
/// can be posted to from this device until they confirm.
struct CircleConfirmMembersSheet: View {
  let circleName: String
  let roster: CircleRoster
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let onCancel: () -> Void
  /// The included DIDs and whether later additions see earlier posts.
  let onConfirm: (Set<String>, Bool) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var included: Set<String>
  @State private var newMembersSeeHistory: Bool

  private let entries: [CircleConfirmationEntry]

  init(
    circleName: String, roster: CircleRoster,
    profiles: [String: AppBskyActorDefs.ProfileViewDetailed],
    onCancel: @escaping () -> Void, onConfirm: @escaping (Set<String>, Bool) -> Void
  ) {
    self.circleName = circleName
    self.roster = roster
    self.profiles = profiles
    self.onCancel = onCancel
    self.onConfirm = onConfirm
    let entries = CircleConfirmationEntry.entries(for: roster)
    self.entries = entries
    _included = State(initialValue: Set(entries.filter(\.startsIncluded).map(\.id)))
    _newMembersSeeHistory = State(initialValue: roster.needsConfirmation != .noList && roster.newMembersSeeHistory)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          VStack(alignment: .leading, spacing: Space.sm) {
            Text(CircleMemberListCopy.confirmTitle(circle: circleName))
              .appFont(AppTextRole.prominentHeading)
              .foregroundStyle(theme.text(.primary))
              .accessibilityAddTraits(.isHeader)
            Text(CircleMemberListCopy.confirmExplanation(roster.needsConfirmation ?? .noList))
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        Section {
          if entries.isEmpty {
            Text("No additional members yet.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          ForEach(entries) { entry in
            Toggle(isOn: inclusion(of: entry)) {
              CircleMemberIdentity(did: entry.did, profile: profiles[entry.id], detail: detail(entry.standing))
            }
          }
        }
        Section {
          Toggle(CircleManagementCopy.historyToggleLabel, isOn: $newMembersSeeHistory)
            .appFont(AppTextRole.body)
        }
      }
      .navigationTitle("Members")
      .catbirdSheetToolbar(
        onCancel: onCancel, confirmTitle: "Confirm",
        onConfirm: { onConfirm(included, newMembersSeeHistory) }
      )
    }
    .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    .accessibilityIdentifier("circleManagement.confirmSheet")
  }

  private func inclusion(of entry: CircleConfirmationEntry) -> Binding<Bool> {
    Binding(
      get: { included.contains(entry.id) },
      set: { isOn in
        if isOn { included.insert(entry.id) } else { included.remove(entry.id) }
      }
    )
  }

  private func detail(_ standing: CircleConfirmationEntry.Standing) -> String? {
    switch standing {
    case .onBothLists, .nothingToCompare: return nil
    case .onlyOnServer: return CircleMemberListCopy.onlyOnServer
    case .notOnServer: return CircleMemberListCopy.notOnServer
    }
  }
}

/// The people about to be added to an encrypted Circle.
struct CirclePendingAdd: Identifiable {
  let id = UUID()
  let dids: [DID]
}

/// Says what the added people will see, and asks about the time someone was
/// removed when adding them back.
struct CircleAddMembersSheet: View {
  let dids: [DID]
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let seesEarlierPosts: Bool
  let includesRemovedMember: Bool
  let onCancel: () -> Void
  /// Whether people added back also see posts from while they were removed.
  let onAdd: (Bool) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var includeMissedPosts = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          ForEach(dids, id: \.self) { did in
            CircleMemberIdentity(did: did, profile: profiles[did.didString()])
          }
        } footer: {
          Text(seesEarlierPosts ? CircleMemberListCopy.seesEarlierPosts : CircleMemberListCopy.seesNewPosts)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        if includesRemovedMember {
          Section {
            Toggle(CircleMemberListCopy.includeMissedPosts, isOn: $includeMissedPosts)
              .appFont(AppTextRole.body)
              .accessibilityIdentifier("circleManagement.includeMissedPosts")
          }
        }
      }
      .navigationTitle("Add Members")
      .catbirdSheetToolbar(
        onCancel: onCancel, confirmTitle: "Add", onConfirm: { onAdd(includeMissedPosts) }
      )
    }
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true)
  }
}

/// Dedicated confirmation sheet for upgrading a plaintext Circle to end-to-end
/// encryption, showing transition disclosures, member coverage, excluded
/// members, and inline progress/retry controls.
struct CircleUpgradeEncryptionSheet: View {
  let viewModel: CircleManagementViewModel
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let isAuthorizing: Bool
  let onCancel: () -> Void
  let onConfirm: () -> Void
  let onRetryCheck: () async -> Void
  let onRetryActivation: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var hasStartedUpgrade = false
  @State private var isRetryingCheck = false

  private var isSubmitting: Bool {
    viewModel.state == .submitting || isAuthorizing
  }

  private var canTriggerUpgrade: Bool {
    !isSubmitting && !isRetryingCheck && (viewModel.canConfirmUpgrade || viewModel.hasIncompleteUpgrade)
  }

  var body: some View {
    NavigationStack {
      Form {
        transitionSummarySection
        memberCoverageSection
        beforeYouUpgradeSection
        CircleUpgradeStatusSection(
          state: viewModel.state,
          isSubmitting: isSubmitting,
          hasStartedUpgrade: hasStartedUpgrade,
          onRetryUpgrade: triggerUpgrade,
          onRetryActivation: {
            hasStartedUpgrade = true
            onRetryActivation()
          }
        )
      }
      .navigationTitle(CircleManagementCopy.upgradeToEncrypted)
      .platformInlineNavigationTitle()
      .catbirdSheetToolbar(
        onCancel: {
          if !isSubmitting {
            onCancel()
          }
        },
        confirmTitle: "Upgrade",
        confirmDisabled: !canTriggerUpgrade,
        confirmLoading: isSubmitting,
        onConfirm: triggerUpgrade
      )
      .onChange(of: viewModel.state) { _, newState in
        if hasStartedUpgrade, newState == .complete, viewModel.circle.isEncrypted {
          onCancel()
        }
      }
    }
    .interactiveDismissDisabled(isSubmitting)
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true)
    .accessibilityIdentifier("circleManagement.upgradeSheet")
  }

  @ViewBuilder
  private var transitionSummarySection: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Image(systemName: "lock.fill")
            .foregroundStyle(theme.semantic(.success))
            .accessibilityHidden(true)
          Text(viewModel.circle.name)
            .appFont(AppTextRole.prominentHeading)
            .foregroundStyle(theme.text(.primary))
            .accessibilityAddTraits(.isHeader)
        }
        Text(CircleManagementCopy.upgradeNewSpaceSummary)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        Text(CircleManagementCopy.upgradePlaintextRetentionSummary)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  @ViewBuilder
  private var memberCoverageSection: some View {
    Section(CircleManagementCopy.upgradeMemberCoverageHeader) {
      if let blocked = viewModel.upgradeBlockedReason {
        blockedCoverageContent(reason: blocked)
      } else if let coverage = viewModel.upgradeCoverage {
        checkedCoverageContent(coverage)
      } else if case .activationFailed = viewModel.state {
        CircleUpgradeInfoRow(
          systemImage: "checkmark.shield.fill",
          tint: theme.semantic(.success),
          title: CircleManagementCopy.upgradeSpaceCreatedPendingActivation
        )
      } else {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text(CircleManagementCopy.upgradeCheckingEligibility)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
    }
  }

  @ViewBuilder
  private func blockedCoverageContent(reason: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CircleUpgradeInfoRow(
        systemImage: "exclamationmark.triangle.fill",
        tint: theme.semantic(.warning),
        title: reason
      )
      if viewModel.canRetryUpgradeEligibilityCheck {
        Button(CircleManagementCopy.upgradeRetryCheck) {
          Task {
            isRetryingCheck = true
            defer { isRetryingCheck = false }
            await onRetryCheck()
          }
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .disabled(isSubmitting || isRetryingCheck)
        .accessibilityIdentifier("circleManagement.upgradeRetryCheck")
      }
    }
    excludedMemberRows
  }

  @ViewBuilder
  private func checkedCoverageContent(_ coverage: CircleUpgradeCoverage) -> some View {
    if coverage.isEmptyRoster {
      CircleUpgradeInfoRow(
        systemImage: "checkmark.shield.fill",
        tint: theme.semantic(.success),
        title: CircleManagementCopy.upgradeEmptyCircleTitle,
        subtitle: CircleManagementCopy.upgradeEmptyCircleDetail
      )
    } else if coverage.allEligible {
      CircleUpgradeInfoRow(
        systemImage: "checkmark.shield.fill",
        tint: theme.semantic(.success),
        title: CircleManagementCopy.upgradeAllMembersCarryOver(count: coverage.eligibleCount),
        subtitle: CircleManagementCopy.upgradeAllMembersReadyDetail
      )
      reviewEligibleMembersLink(count: coverage.eligibleCount)
    } else {
      CircleUpgradeInfoRow(
        systemImage: "exclamationmark.shield.fill",
        tint: theme.semantic(.warning),
        title: CircleManagementCopy.upgradePartialCarryOver(
          eligibleCount: coverage.eligibleCount,
          totalCount: coverage.totalCount
        ),
        subtitle: CircleManagementCopy.upgradeExcludedMembersDetail(excludedCount: coverage.excludedCount)
      )
      if coverage.eligibleCount > 0 {
        reviewEligibleMembersLink(count: coverage.eligibleCount)
      }
      excludedMemberRows
    }
  }

  @ViewBuilder
  private func reviewEligibleMembersLink(count: Int) -> some View {
    NavigationLink {
      CircleUpgradeMembersReviewView(
        dids: viewModel.upgradeEligible,
        profiles: profiles,
        knownHandles: viewModel.knownHandles
      )
    } label: {
      Text(CircleManagementCopy.upgradeReviewMembers(count: count))
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
    }
    .disabled(isSubmitting)
    .accessibilityIdentifier("circleManagement.upgradeReviewMembers")
  }

  @ViewBuilder
  private var excludedMemberRows: some View {
    ForEach(viewModel.upgradeIneligible, id: \.did) { entry in
      let didString = entry.did.didString()
      HStack(spacing: Space.sm) {
        CircleMemberIdentity(
          did: entry.did,
          profile: profiles[didString],
          detail: CircleManagementCopy.upgradeExcludedMemberBadge,
          fallbackHandle: viewModel.knownHandles[didString]
        )
        Spacer()
        Image(systemName: "lock.slash")
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityHidden(true)
      }
      .accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder
  private var beforeYouUpgradeSection: some View {
    Section(CircleManagementCopy.upgradeBeforeYouUpgradeHeader) {
      CircleUpgradeInfoRow(
        systemImage: "clock.arrow.circlepath",
        tint: theme.text(.secondary),
        title: CircleManagementCopy.upgradeIrreversibleDisclosure
      )
      CircleUpgradeInfoRow(
        systemImage: "key",
        tint: theme.text(.secondary),
        title: CircleManagementCopy.upgradeKeysAutomaticDisclosure
      )
    }
  }

  private func triggerUpgrade() {
    guard canTriggerUpgrade else { return }
    hasStartedUpgrade = true
    onConfirm()
  }
}
