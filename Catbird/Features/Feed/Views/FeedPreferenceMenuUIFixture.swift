#if DEBUG
  import Foundation
  @testable import Petrel
  import SwiftData
  import SwiftUI
  #if os(iOS)
    import UIKit
  #endif

  /// Offline DEBUG fixture exercising the iOS post options menu's "Show More / Show Less"
  /// actions against a local `URLProtocol` with a synthetic viewer and feed generator.
  /// Never authenticates, contacts the network, or persists user data.
  @MainActor
  struct FeedPreferenceMenuUIFixture: View {
    static let screen = "feed-preference-menu"
    static let noFeedbackFlag = "--feed-preference-no-feedback"
    static let failSendFlag = "--feed-preference-fail-send"

    let arguments: [String]

    static func isRequested(arguments: [String]) -> Bool {
      arguments.contains(OnboardingIntelligenceUIFixture.launchArgument)
        && arguments.contains("--intel-offline")
        && arguments.contains("--intel-initial-beat=\(screen)")
        && !arguments.contains {
          $0.hasPrefix("--intel-origin=") || $0.hasPrefix("--intel-debug-viewer-did=")
        }
    }

    #if os(iOS)
      @Environment(\.catbirdTheme) private var catbirdTheme
      @State private var world: FeedPreferenceFixtureWorld?
      @State private var failure: String?
      // periphery:ignore - bound via projected value in SwiftUI view body.
      @State private var path = CatbirdNavigationPath()
      @State private var status = FeedPreferenceFixtureStatus()

      var body: some View {
        Group {
          if let world {
            SceneNavigationHost(
              appState: world.appState, appStateManager: .shared, context: world.sceneContext
            ) {
              NavigationStack(path: $path) {
                FeedCollectionViewWrapper(
                  stateManager: world.stateManager,
                  navigationPath: $path
                )
                .safeAreaInset(edge: .top, spacing: 0) {
                  statusHeader(world: world)
                }
                .navigationTitle(Text(verbatim: "Local Proof Feed"))
                .navigationBarTitleDisplayMode(.inline)
              }
            }
            .applyTheme(world.appState.themeManager, appSettings: world.appState.appSettings)
            .environment(\.fontManager, world.appState.fontManager)
            .toastContainer(using: world.appState.toastManager)
            .modelContainer(world.container)
            .preferredColorScheme(preferredScheme)
          } else if let failure {
            CatbirdNotice(
              tone: .danger,
              title: Text(verbatim: "Feed Preference Fixture Failed"),
              message: Text(verbatim: failure)
            )
            .padding(Space.screenMargin)
            .accessibilityIdentifier("feedPref.fixture.failure")
          } else {
            VStack(spacing: Space.md) {
              BirdSpinner()
              Text(verbatim: "Preparing feed preference menu…")
                .appFont(AppTextRole.subheadline)
            }
          }
        }
        .task { await prepare() }
        .onDisappear { teardown() }
      }

      private var preferredScheme: ColorScheme {
        if arguments.contains("--intel-dark") || arguments.contains("--intel-true-black") {
          return .dark
        }
        return .light
      }

      private func statusHeader(world: FeedPreferenceFixtureWorld) -> some View {
        HStack(spacing: Space.sm) {
          Text(verbatim: status.summary)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .accessibilityIdentifier("feedPref.fixture.status")
          Spacer(minLength: Space.sm)
          Button {
            Task {
              await world.appState.feedFeedbackManager.flushInteractions(
                forFeedURI: FeedPreferenceFixtureData.feedURI
              )
            }
          } label: {
            Text(verbatim: "Deliver")
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
          .catbirdMinHitTarget()
          .accessibilityIdentifier("feedPref.fixture.flush")
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.sm)
        .background(catbirdTheme.surface(.elevated))
      }

      private func prepare() async {
        guard world == nil, failure == nil else { return }
        do {
          let acceptsInteractions = !arguments.contains(Self.noFeedbackFlag)
          let failSend = arguments.contains(Self.failSendFlag)
          world = try await FeedPreferenceFixtureWorld.make(
            arguments: arguments,
            acceptsInteractions: acceptsInteractions,
            failSend: failSend,
            status: status
          )
        } catch {
          failure = error.localizedDescription
        }
      }

      private func teardown() {
        world?.sceneContext.invalidate()
        world?.appState.cleanup()
        world = nil
        FeedPreferenceFixtureProtocol.uninstall()
      }
    #else
      var body: some View {
        CatbirdNotice(
          tone: .warning,
          message: Text(verbatim: "The offline feed preference menu fixture requires iOS.")
        )
        .padding(Space.screenMargin)
      }
    #endif
  }

  #if os(iOS)
    @MainActor @Observable
    private final class FeedPreferenceFixtureStatus {
      var moreCount = 0
      var lessCount = 0
      var proxyValidCount = 0
      var unexpectedCount = 0

      var summary: String {
        "more=\(moreCount) less=\(lessCount) proxy=\(proxyValidCount) unexpected=\(unexpectedCount)"
      }

      func apply(_ snapshot: FeedPreferenceFixtureProtocol.Snapshot) {
        moreCount = snapshot.moreCount
        lessCount = snapshot.lessCount
        proxyValidCount = snapshot.proxyValidCount
        unexpectedCount = snapshot.unexpectedCount
      }
    }

    @MainActor
    private final class FeedPreferenceFixtureWorld {
      let appState: AppState
      let sceneContext: SceneNavigationContext
      let container: ModelContainer
      // periphery:ignore - retained to keep PreferencesManager's weak client alive.
      let client: ATProtoClient
      let stateManager: FeedStateManager

      private init(
        appState: AppState,
        sceneContext: SceneNavigationContext,
        container: ModelContainer,
        client: ATProtoClient,
        stateManager: FeedStateManager
      ) {
        self.appState = appState
        self.sceneContext = sceneContext
        self.container = container
        self.client = client
        self.stateManager = stateManager
      }

      static func make(
        arguments: [String],
        acceptsInteractions: Bool,
        failSend: Bool,
        status: FeedPreferenceFixtureStatus
      ) async throws -> FeedPreferenceFixtureWorld {
        try requireUnauthenticatedHost()
        let viewerDID = FeedPreferenceFixtureData.viewerDID
        let feedURI = try ATProtocolURI(uriString: FeedPreferenceFixtureData.feedURI)
        let suiteName = "feed.pref.menu.fixture.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
          throw FixtureError.defaultsUnavailable
        }
        guard let baseURL = URL(string: "https://127.0.0.1") else {
          throw FixtureError.invalidBaseURL
        }

        try FeedPreferenceFixtureProtocol.install(
          acceptsInteractions: acceptsInteractions,
          failSend: failSend
        ) { snapshot in
          Task { @MainActor in status.apply(snapshot) }
        }
        let client = await ATProtoClient(baseURL: baseURL)
        let (container, settings) = try makeContainer(accountDID: viewerDID, arguments: arguments)
        let state = makeAppState(
          viewerDID: viewerDID, client: client, container: container, settings: settings,
          defaults: defaults
        )
        let context = makeSceneContext(state: state, container: container, defaults: defaults)
        let stateManager = try await makeFeedStateManager(
          feedURI: feedURI, client: client, state: state
        )
        return FeedPreferenceFixtureWorld(
          appState: state, sceneContext: context, container: container, client: client,
          stateManager: stateManager
        )
      }

      private static func makeContainer(
        accountDID: String, arguments: [String]
      ) throws -> (ModelContainer, AppSettingsModel) {
        let container = try ModelContainer(
          for: AppSettingsModel.self, Preferences.self, DraftPost.self,
          configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let settings = AppSettingsModel(accountDID: accountDID)
        settings.showTrendingTopics = false
        settings.showTrendingVideos = false
        if arguments.contains("--intel-true-black") {
          settings.theme = "dark"
          settings.darkThemeMode = "black"
        } else if arguments.contains("--intel-dark") {
          settings.theme = "dark"
          settings.darkThemeMode = "dim"
        } else {
          settings.theme = "light"
          settings.darkThemeMode = "dim"
        }
        let prefs = Preferences(accountDID: accountDID)
        prefs.hasConfirmedServerPreferences = true
        container.mainContext.insert(settings)
        container.mainContext.insert(prefs)
        try container.mainContext.save()
        return (container, settings)
      }

      private static func makeAppState(
        viewerDID: String, client: ATProtoClient, container: ModelContainer,
        settings: AppSettingsModel, defaults: UserDefaults
      ) -> AppState {
        let state = AppState(userDID: viewerDID, client: client, regulatoryChecker: NoAgePrompt())
        state.appSettings.persistence.standardDefaults = defaults
        state.appSettings.persistence.sharedDefaults = defaults
        state.appSettings.initialize(with: container.mainContext, accountDID: viewerDID)
        state.themeManager.applyTheme(
          theme: settings.theme, darkThemeMode: settings.darkThemeMode,
          accentColor: settings.accentColor
        )
        state.composerDraftManager.configureForTesting(modelContext: container.mainContext)
        state.preferencesManager.configure(accountDID: viewerDID)
        state.preferencesManager.setModelContext(container.mainContext)
        state.preferencesManager.updateClient(client)
        state.feedFeedbackManager = makeFeedbackManager(viewerDID: viewerDID, client: client)
        return state
      }

      private static func makeFeedbackManager(
        viewerDID: String, client: ATProtoClient
      ) -> FeedFeedbackManager {
        FeedFeedbackManager(
          accountDID: viewerDID,
          accountServiceWork: AccountServiceWork(),
          transport: FeedFeedbackManager.Transport(
            authenticatedDID: { viewerDID },
            send: { destination, interactions in
              let input = AppBskyFeedSendInteractions.Input(
                feed: try ATProtocolURI(uriString: destination.target.feedURI),
                interactions: try interactions.map { item in
                  AppBskyFeedDefs.Interaction(
                    item: try ATProtocolURI(uriString: item.itemURI),
                    event: item.event,
                    feedContext: item.feedContext,
                    reqId: item.requestID
                  )
                }
              )
              let network = await client.networkService
              let request = try await network.createURLRequest(
                endpoint: "app.bsky.feed.sendInteractions",
                method: "POST",
                headers: ["Content-Type": "application/json", "Accept": "application/json"],
                body: try JSONEncoder().encode(input),
                queryItems: nil
              )
              let headers = ["atproto-proxy": "\(destination.target.generatorDID)#bsky_fg"]
              let (_, response) = try await network.performRequest(
                request, skipTokenRefresh: true, additionalHeaders: headers
              )
              guard (200...299).contains(response.statusCode) else {
                throw FixtureError.unconfirmedStatus(response.statusCode)
              }
            }
          )
        )
      }

      private static func makeSceneContext(
        state: AppState, container: ModelContainer, defaults: UserDefaults
      ) -> SceneNavigationContext {
        let draftManager = ComposerDraftManager(
          accountDID: state.userDID, modelContext: container.mainContext, defaults: defaults
        )
        let sceneID = UUID()
        let editingSession = SceneComposerEditingSession(
          manager: draftManager, accountDID: state.userDID, sceneID: sceneID, defaults: defaults
        )
        return SceneNavigationContext(
          appState: state, sceneID: sceneID, composerEditingSession: editingSession
        )
      }

      private static func makeFeedStateManager(
        feedURI: ATProtocolURI, client: ATProtoClient, state: AppState
      ) async throws -> FeedStateManager {
        let generatorView = try await state.feedGeneratorInfoCache.generator(
          for: feedURI, client: client
        )
        state.feedGeneratorInfoCache.store(generatorView, forFeedURI: feedURI.uriString())
        let fetchType: FetchType = .feed(feedURI)
        let feedManager = FeedManager(client: client, fetchType: fetchType)
        let feedModel = FeedModel(feedManager: feedManager, appState: state)
        let stateManager = FeedStateManager(
          appState: state, feedModel: feedModel, feedType: fetchType
        )
        await feedModel.loadFeed(fetch: fetchType, forceRefresh: true)
        stateManager.hasReachedEnd = true
        guard !feedModel.posts.isEmpty else { throw FixtureError.emptyFeed }
        return stateManager
      }

      private static func requireUnauthenticatedHost() throws {
        let shared = AppStateManager.shared
        guard shared.authentication.client == nil,
          shared.authentication.state.userDID == nil,
          !shared.authentication.state.isAuthenticating,
          shared.lifecycle.appState == nil,
          shared.lifecycle.userDID == nil
        else { throw FixtureError.authenticatedHost }
      }

      private enum FixtureError: LocalizedError {
        case authenticatedHost
        case defaultsUnavailable
        case invalidBaseURL
        case emptyFeed
        case unconfirmedStatus(Int)

        var errorDescription: String? {
          switch self {
          case .authenticatedHost:
            "Use an unauthenticated simulator session for FeedPreferenceMenuUIFixture."
          case .defaultsUnavailable:
            "Failed to initialize isolated UserDefaults suite."
          case .invalidBaseURL:
            "Invalid local fixture base URL."
          case .emptyFeed:
            "Offline fixture feed loaded no posts."
          case .unconfirmedStatus(let status):
            "Local feed generator returned status \(status)."
          }
        }
      }

      private struct NoAgePrompt: AgeRegulatoryChecking {
        func preflight() async -> PlatformAgeSignal {
          PlatformAgeSignal(
            requirement: .none, ageBand: nil, significantChangeConsentRequired: false
          )
        }

        @MainActor func requestAgeBand(from viewController: UIViewController) async throws
          -> AgeBand?
        { nil }
      }
    }
  #endif
#endif
