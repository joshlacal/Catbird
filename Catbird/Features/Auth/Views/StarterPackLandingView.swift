import Foundation
import OSLog
import Petrel
import SwiftUI

/// Logged-out landing screen for starter pack links, allowing newcomers to curate accounts and feeds before joining.
public struct StarterPackLandingView: View {
  let flowID: UUID
  let starterPackURI: ATProtocolURI
  var onDismiss: (() -> Void)?

  @Environment(\.dismiss) var dismiss
  @Environment(AppStateManager.self) var appStateManager
  @Environment(\.displayScale) var displayScale
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.catbirdTheme) var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  static let memberPageSize = 25

  @State var starterPack: AppBskyGraphDefs.StarterPackView?
  @State var memberCuration = StarterPackMemberCuration()
  @State var isLoadingMoreMembers: Bool = false
  @State private(set) var confirmation = StarterPackConfirmation()
  @State var excludedFeedURIs: Set<String> = []
  @State var expandedMemberDIDs: Set<String> = []
  @State var expandedFeedURIs: Set<String> = []
  @State var isLoading: Bool = true
  @State var errorMessage: String?
  @State var activeSheet: LandingSheet?
  @State var pendingAuthAfterAgreement: PendingAuthSheet?
  @AppStorage(CommunityStandards.acceptedAgreementVersionKey) var acceptedAgreementVersion = 0
  let logger = Logger(subsystem: "blue.catbird", category: "StarterPackLandingView")

  var isConfirmingSelection: Bool { confirmation.task != nil }

  var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  enum PendingAuthSheet: Hashable {
    case signup
    case login

    var authMode: LoginView.AuthMode {
      switch self {
      case .signup: return .signup
      case .login: return .login
      }
    }
  }

  enum LandingSheet: Identifiable {
    case communityStandards(next: PendingAuthSheet)
    case login(PendingAuthSheet)

    var id: String {
      switch self {
      case .communityStandards(let next): return "communityStandards-\(next)"
      case .login(let target): return "login-\(target)"
      }
    }
  }

  public init(flowID: UUID = UUID(), starterPackURI: ATProtocolURI, onDismiss: (() -> Void)? = nil) {
    self.flowID = flowID
    self.starterPackURI = starterPackURI
    self.onDismiss = onDismiss
  }

  public init?(flowID: UUID = UUID(), uriString: String, onDismiss: (() -> Void)? = nil) {
    guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
    self.flowID = flowID
    self.starterPackURI = uri
    self.onDismiss = onDismiss
  }

  public var body: some View {
    NavigationStack {
      ZStack {
        theme.surface(.canvas)
          .ignoresSafeArea()

        if isLoading {
          ProgressView("Loading starter pack…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        } else if let error = errorMessage {
          unavailableView(message: error)
        } else if let pack = starterPack {
          contentView(pack)
        }
      }
      .navigationTitle("Starter Pack")
      .modifier(OnboardingInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            handleDismiss()
          }
        }
      }
      .sheet(
        item: $activeSheet,
        onDismiss: handleSheetDismiss,
        content: sheetContent
      )
      .onChange(of: appStateManager.lifecycle) { _, newLifecycle in
        if newLifecycle.isAuthenticated {
          handleDismiss()
        }
      }
      .task {
        StarterPackOnboardingManager.shared.activateLanding(flowID: flowID)
        await fetchStarterPack()
      }
      .onDisappear { confirmation.cancel() }
    }
    .modifier(StarterPackLandingSheetSizingModifier())
  }

  // MARK: - Curation State Helpers

  var selectedMemberCount: Int {
    memberCuration.selectedMemberCount
  }

  func selectedFeeds(in pack: AppBskyGraphDefs.StarterPackView) -> [AppBskyFeedDefs.GeneratorView] {
    (pack.feeds ?? []).filter { !excludedFeedURIs.contains($0.uri.uriString()) }
  }

  func allFeedsSelected(in pack: AppBskyGraphDefs.StarterPackView) -> Bool {
    let feeds = pack.feeds ?? []
    return !feeds.isEmpty && feeds.allSatisfy { !excludedFeedURIs.contains($0.uri.uriString()) }
  }

  func primaryJoinButtonTitle(for pack: AppBskyGraphDefs.StarterPackView) -> String {
    let peopleCount = selectedMemberCount
    let feedsCount = selectedFeeds(in: pack).count

    if peopleCount > 0 && feedsCount > 0 {
      let peoplePart = peopleCountLabel(peopleCount)
      let feedsPart = feedsCountLabel(feedsCount)
      return String(
        localized: "Join with \(peoplePart) & \(feedsPart)",
        comment: "Primary button label showing selected people and feed counts when joining a starter pack."
      )
    } else if peopleCount > 0 {
      let peoplePart = peopleCountLabel(peopleCount)
      return String(
        localized: "Join with \(peoplePart)",
        comment: "Primary button label showing selected people count when joining a starter pack."
      )
    } else if feedsCount > 0 {
      let feedsPart = feedsCountLabel(feedsCount)
      return String(
        localized: "Join with \(feedsPart)",
        comment: "Primary button label showing selected feed count when joining a starter pack."
      )
    }
    return String(
      localized: "Join This Starter Pack",
      comment: "Fallback primary button label for joining a starter pack."
    )
  }

  private func peopleCountLabel(_ count: Int) -> String {
    count == 1
      ? String(localized: "1 Person", comment: "Singular count of selected people in starter pack join CTA.")
      : String(
        localized: "\(count) People",
        comment: "Plural count of selected people in starter pack join CTA."
      )
  }

  private func feedsCountLabel(_ count: Int) -> String {
    count == 1
      ? String(localized: "1 Feed", comment: "Singular count of selected feeds in starter pack join CTA.")
      : String(
        localized: "\(count) Feeds",
        comment: "Plural count of selected feeds in starter pack join CTA."
      )
  }

  // MARK: - Main Content View

  private func contentView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        editorialHeader(pack)
        summaryStrip(pack)

        if case .unavailable(let unavailableMessage) = memberCuration.loadStatus {
          unavailableMembersSection(message: unavailableMessage)
        } else if !memberCuration.loadedMembers.isEmpty {
          membersSection
        }

        if let feeds = pack.feeds, !feeds.isEmpty {
          feedsSection(feeds, in: pack)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.xxl)

      if dynamicTypeSize.isAccessibilitySize {
        bottomActionStack(for: pack)
      }
    }
    .safeAreaInset(edge: .bottom) {
      if !dynamicTypeSize.isAccessibilitySize {
        bottomActionStack(for: pack)
      }
    }
  }

  private func handleSheetDismiss() {
    if let next = pendingAuthAfterAgreement {
      pendingAuthAfterAgreement = nil
      activeSheet = .login(next)
    }
  }

  @ViewBuilder
  private func sheetContent(for sheet: LandingSheet) -> some View {
    switch sheet {
    case .communityStandards(let next):
      CommunityStandardsAgreementView(
        onAgree: {
          CommunityStandards.recordAcceptanceBeforeSignIn()
          pendingAuthAfterAgreement = next
          activeSheet = nil
        },
        onCancel: {
          pendingAuthAfterAgreement = nil
          activeSheet = nil
        }
      )
    case .login(let target):
      LoginView(initialAuthMode: target.authMode, isPresentedModally: true)
        .environment(appStateManager)
    }
  }
}
