import Petrel
import SwiftUI

extension EnvironmentValues {
  /// The signed-out UI fixture injects an isolated simulated account.
  @Entry var communityReviewOverride: CommunityReviewDependencies?
}

struct CommunityReviewView: View {
  let viewerDID: String
  let catalogVersion: String
  let people: [HydratedRecommendedProfile]
  let feeds: [HydratedFeedOption]
  let service: any CatbirdIntelligenceServicing
  let followSources: [String: Int]
  let feedSources: [String: Int]
  let recoverySources: Set<Int>
  let communityID: Int?
  let onApplied: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.communityReviewOverride) private var injected
  @State private var session: CommunityReviewSession?
  @State private var path = CatbirdNavigationPath()
  @State private var inspection = CommunityProfileInspection()
  @State private var failedPin: String?
  @State private var checkedRevision: CommunityVisibility.Revision?
  @State private var destinationRevision: CommunityVisibility.Revision?
  @AccessibilityFocusState private var headingFocused: Bool

  init(id: CommunityIdentity, community: CommunityVisibility.Resolved, service: any CatbirdIntelligenceServicing) {
    self.viewerDID = id.viewerDID
    self.catalogVersion = id.catalogVersion
    self.people = community.people
    self.feeds = community.feeds
    self.service = service
    self.followSources = [:]
    self.feedSources = [:]
    self.recoverySources = []
    self.communityID = id.communityID
    self.onApplied = {}
  }

  init(
    viewerDID: String, catalogVersion: String, people: [HydratedRecommendedProfile],
    feeds: [HydratedFeedOption], service: any CatbirdIntelligenceServicing,
    followSources: [String: Int] = [:], feedSources: [String: Int] = [:],
    recoverySources: Set<Int>, onApplied: @escaping () -> Void
  ) {
    self.viewerDID = viewerDID
    self.catalogVersion = catalogVersion
    self.people = people
    self.feeds = feeds
    self.service = service
    self.followSources = followSources
    self.feedSources = feedSources
    self.recoverySources = recoverySources
    self.communityID = nil
    self.onApplied = onApplied
  }

  private var activeViewer: Bool {
    !viewerDID.isEmpty && viewerDID == appState.userDID && !appState.isAccountSwitchSuspended
      && !appState.isTransitioningAccounts && appState.ageAccess.allows(.generalContent)
      && (injected != nil || canOpenDestinations)
  }

  private var canOpenDestinations: Bool {
    injected == nil && CommunityReviewDependencies.isLive(service: service, appState: appState, viewerDID: viewerDID)
  }

  var body: some View {
    let revision = CommunityVisibility.revision(for: appState)
    let refresh = scenePhase == .active && activeViewer && path.isEmpty ? revision : nil
    let destinationIsCurrent = destinationRevision == revision && canOpenDestinations && activeViewer
    // Observe these values here, even when the deferred content is still loading.
    let revisionIsChecked = checkedRevision == revision
    let pinToRetry = failedPin
    NavigationStack(path: $path) {
      PlatformAgeProtectedContent(operation: .generalContent) {
        content(revisionIsChecked: revisionIsChecked, pinToRetry: pinToRetry)
          .disabled(inspection.checking != nil)
      }
      .navigationTitle("Feeds & People")
      .navigationDestination(for: CatbirdRoute.self) { route in
        if destinationIsCurrent {
          NavigationHandler.viewForRoute(route, path: $path, appState: appState)
        }
      }
      .toolbar {
        if path.isEmpty {
          ToolbarItem(placement: .cancellationAction) {
            Button {
              close()
            } label: {
              Text(session?.current.hasApplied == true ? "Close" : "Cancel")
                .frame(minHeight: ControlHeight.minHitTarget)
            }
            .disabled(writing)
            .accessibilityIdentifier("community.review.close")
          }
        }
      }
    }
    .trackingModerationPolicy(of: appState)
    // Keep the read attached to the sheet as the progress view changes.
    .task(id: refresh) {
      if let refresh { await checkSuggestions(for: refresh) }
    }
    .interactiveDismissDisabled(writing)
    .onChange(of: revision) { _, _ in
      inspection.cancel()
      path = CatbirdNavigationPath()
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active {
        inspection.cancel()
        checkedRevision = nil
      }
      if phase == .background { path = CatbirdNavigationPath() }
    }
    .onChange(of: session?.hasResults) { _, applied in
      // Record completion before a swipe. The presenting sheet advances setup
      // only after dismissal, leaving results and retry controls on screen.
      if applied == true, activeViewer { onApplied() }
    }
    .onChange(of: activeViewer) { _, active in
      if !active {
        session?.end()
        dismiss()
      }
    }
    .onDisappear {
      inspection.cancel()
      session?.end()
    }
  }

  private var writing: Bool { session?.writing == true }

  private func close() {
    guard !writing else { return }
    if session?.hasResults == true, activeViewer { onApplied() }
    session?.end()
    dismiss()
  }

  @ViewBuilder
  private func content(revisionIsChecked: Bool, pinToRetry: String?) -> some View {
    if !activeViewer || session?.current.accountChanged == true {
      CatbirdNotice(tone: .warning, message: "Reopen this community from your current account.")
        .padding(Space.screenMargin)
    } else if session?.current.catalogChanged == true {
      CatbirdNotice(tone: .info, message: "These suggestions changed. Reopen the community to see the latest choices.")
        .padding(Space.screenMargin)
    } else if session?.current.reviewSuperseded == true {
      CatbirdNotice(
        tone: .info,
        message: "This review changed or expired. Close it and reopen the community to check your account."
      )
      .padding(Space.screenMargin)
      .accessibilityIdentifier("community.review.outdated")
    } else if let session, !session.loading, session.needsCheck {
      CatbirdNotice(
        tone: .warning, message: "Couldn’t check these suggestions. Try again when your account is available.",
        actionTitle: "Check Again",
        action: {
          Task {
            guard self.session === session, !session.ended else { return }
            await checkSuggestions(for: CommunityVisibility.revision(for: appState))
          }
        }
      )
      .padding(Space.screenMargin)
    } else if let session, session.prepared, !session.loading, !session.ended, scenePhase == .active,
      revisionIsChecked
    {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          introduction(session)
          choices(session, pinToRetry: pinToRetry)
            .disabled(session.isBusy)
          if session.current.hasUnresolved {
            CommunityReviewRecovery(session: session, announce: announce)
          }
        }
        .padding(Space.screenMargin)
        .catbirdMeasure(.form)
      }
      .id(session.review == nil ? "choose" : (session.current.hasApplied ? "results" : "review"))
      .safeAreaInset(edge: .bottom) { controls(session) }
      .background(theme.surface(.canvas))
    } else {
      ProgressView("Checking suggestions…")
        .frame(minHeight: ControlHeight.minHitTarget)
    }
  }

  private func checkSuggestions(for revision: CommunityVisibility.Revision) async {
    guard !Task.isCancelled, activeViewer, scenePhase == .active, path.isEmpty else { return }
    let activeSession = sessionForReview()
    await activeSession.load()
    guard !Task.isCancelled, activeViewer, scenePhase == .active, path.isEmpty,
      activeSession === session, !activeSession.ended, revision == CommunityVisibility.revision(for: appState)
    else { return }
    checkedRevision = revision
  }

  private func sessionForReview() -> CommunityReviewSession {
    if let session, !session.ended { return session }
    let dependencies =
      injected
      ?? .live(
        appState: appState, service: service, communityID: communityID, followSources: followSources,
        feedSources: feedSources, recoverySources: recoverySources, identity: .init(people: people, feeds: feeds))
    let created = CommunityReviewSession(
      accountDID: viewerDID, catalogVersion: catalogVersion,
      people: people, feeds: feeds, dependencies: dependencies)
    session = created
    return created
  }

  private func profileAction(
    _ person: HydratedRecommendedProfile, in session: CommunityReviewSession
  ) -> (() -> Void)? {
    guard canOpenDestinations, let revision = checkedRevision,
      CommunityProfileInspection.canInspect(person, in: session)
    else { return nil }
    let model = session.current
    return {
      Task {
        guard canOpenDestinations, activeViewer, scenePhase == .active else { return }
        let result = await inspection.verify(
          person, viewerDID: viewerDID, catalogVersion: catalogVersion,
          dependencies: .live(
            appState: appState, service: service, communityID: communityID, followSources: followSources,
            feedSources: feedSources, identity: .init(people: [person], feeds: []), purpose: .profile)
        ) {
          self.session === session && session.current === model && path.isEmpty
            && checkedRevision == revision && revision == CommunityVisibility.revision(for: appState)
            && CommunityProfileInspection.canInspect(person, in: session)
        }
        switch result {
        case .open(let did):
          // Re-read follow state after a person follows or blocks from the profile.
          checkedRevision = nil
          destinationRevision = revision
          path.append(NavigationDestination.profile(did))
        case .refresh:
          await session.load()
        case .interrupted:
          break
        }
      }
    }
  }
}

extension CommunityReviewView {
  @ViewBuilder
  private func introduction(_ session: CommunityReviewSession) -> some View {
    Group {
      if session.current.hasApplied {
        CatbirdSectionHeader(session.isBusy ? "Updating your account…" : "Your results")
      } else if session.review != nil {
        CatbirdSectionHeader("Review changes")
      } else {
        CatbirdSectionHeader("Choose what to add")
      }
    }
    .accessibilityFocused($headingFocused)
    CommunityReviewExplanation(session: session)
  }

  @ViewBuilder
  private func choices(_ session: CommunityReviewSession, pinToRetry: String?) -> some View {
    let model = session.current
    if model.people.isEmpty && model.feeds.isEmpty {
      CatbirdNotice(message: "There are no suggestions to add right now.")
    }
    if !model.feeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.xs) {
        CatbirdSectionHeader(model.hasApplied ? "Feeds" : "Feeds to pin")
        ForEach(model.feeds) { feed in
          CommunityReviewRow(item: .feed(feed), session: session) {
            Task {
              await session.retry(.pin(feed.uri), in: model)
              announce(model)
            }
          }
          if canOpenDestinations, let revision = checkedRevision, let uri = try? ATProtocolURI(uriString: feed.uri),
            Self.canManagePin(feed.uri, in: session)
          {
            if pinToRetry == feed.uri {
              CatbirdNotice(tone: .warning, message: "Couldn’t refresh your feed list. Try Manage pin again.")
            }
            Button("Manage pin") {
              Task { await openPinnedFeed(uri, in: session, revision: revision) }
            }
            .buttonStyle(.catbird(.quiet, size: .md))
            .accessibilityLabel(Text("Manage pin for \(feed.displayName)"))
            .accessibilityHint("Opens the feed where you can unpin it")
            .accessibilityIdentifier("community.review.managePin")
          }
        }
      }
    }
    if !model.people.isEmpty {
      VStack(alignment: .leading, spacing: Space.xs) {
        CatbirdSectionHeader(model.hasApplied ? "People" : "People to follow")
        ForEach(model.people) { person in
          CommunityReviewRow(
            item: .person(person), session: session,
            onOpenProfile: profileAction(person, in: session),
            checkingProfile: inspection.checking == person.did
          ) {
            Task {
              await session.retry(.follow(person.did), in: model)
              announce(model)
            }
          }
        }
      }
    }
  }

  private func openPinnedFeed(
    _ uri: ATProtocolURI, in session: CommunityReviewSession, revision: CommunityVisibility.Revision
  ) async {
    let model = session.current
    let key = uri.uriString()
    failedPin = nil
    let result = await inspection.verifyPin(
      key, in: session,
      isCurrent: {
        canOpenDestinations && activeViewer && scenePhase == .active && path.isEmpty
          && self.session === session && session.current === model && checkedRevision == revision
          && revision == CommunityVisibility.revision(for: appState)
      },
      locallyPinned: { appState.feedLibraryActions.membership(for: uri) == .pinned },
      refresh: { try await Self.refreshPins(for: viewerDID, in: appState) })
    switch result {
    case .open:
      destinationRevision = revision
      path.append(NavigationDestination.feed(uri))
    case .refresh: failedPin = key
    case .interrupted: break
    }
  }

  @ViewBuilder
  private func controls(_ session: CommunityReviewSession) -> some View {
    if let review = session.review {
      VStack(spacing: Space.sm) {
        if review.hasApplied {
          Button("Done") { close() }
            .accessibilityIdentifier("community.review.done")
        } else {
          if review.canApply {
            Button("Apply Changes") {
              Task {
                guard activeViewer, session.review === review else { return }
                await session.apply(review)
                announce(review)
              }
            }
            .accessibilityIdentifier("community.review.apply")
          }
          Button("Edit Choices") {
            Task { await session.edit() }
          }
          .buttonStyle(.catbird(.quiet, size: .lg, fullWidth: true))
          .accessibilityIdentifier("community.review.edit")
        }
      }
      .disabled(session.isBusy)
      .modifier(CommunityReviewFooter())
    } else if session.canReview {
      Button("Review Choices (\(session.selection.count))") {
        Task {
          await session.preview()
          headingFocused = true
        }
      }
      .accessibilityIdentifier("community.review.preview")
      .modifier(CommunityReviewFooter())
    }
  }

  private func announce(_ model: CommunityReviewModel) {
    guard activeViewer, scenePhase == .active, let session, !session.ended, session.current === model,
      !session.isBusy, !model.accountChanged, !model.catalogChanged, !model.reviewSuperseded
    else { return }
    headingFocused = true
    AccessibilityNotification.Announcement(CommunityReviewSummary.announcement(for: model)).post()
  }
}
