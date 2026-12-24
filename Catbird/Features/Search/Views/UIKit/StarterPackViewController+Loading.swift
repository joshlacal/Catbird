#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Loading & Content Mounting

  extension StarterPackViewController {
    func startLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.state.resolvedURI == nil, let code = self.shortCode {
          await self.resolveShortCode(code)
        }
        guard !Task.isCancelled, let uri = self.state.resolvedURI else { return }
        await self.loadStarterPack(uri: uri)
      }
    }

    private func resolveShortCode(_ code: String) async {
      self.state.isLoading = true
      self.state.errorMessage = nil

      guard let url = URL(string: "https://go.bsky.app/\(code)") else {
        self.state.errorMessage = String(
          localized: "This starter pack link isn’t valid.",
          comment: "Error message when a short starter pack URL is malformed"
        )
        self.state.isLoading = false
        return
      }
      let notFoundMessage = String(
        localized: "This starter pack couldn’t be found. The link may have expired.",
        comment: "Error message when a short starter pack link cannot be resolved"
      )

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      request.setValue("application/json", forHTTPHeaderField: "Accept")

      do {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard !Task.isCancelled else { return }
        guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
          self.state.errorMessage = notFoundMessage
          self.state.isLoading = false
          return
        }
        if let candidate = Self.extractShortLinkCandidate(from: data, response: http),
          let uri = await self.resolveCandidateURI(candidate)
        {
          self.state.resolvedURI = uri
          return
        }
        self.state.errorMessage = notFoundMessage
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "open this starter pack")
      }
      self.state.isLoading = false
    }

    private static func extractShortLinkCandidate(
      from data: Data,
      response: HTTPURLResponse
    ) -> String? {
      if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let candidate = json["url"] as? String ?? json["uri"] as? String ?? json["redirect"] as? String
      {
        return candidate
      }
      return response.value(forHTTPHeaderField: "Location")
    }

    private func resolveCandidateURI(_ candidate: String) async -> ATProtocolURI? {
      if candidate.starts(with: "at://"), let uri = try? ATProtocolURI(uriString: candidate) {
        return uri
      }
      if case .starterPack(let uri)? = await self.sceneContext.urlHandler.parseDestination(from: candidate) {
        return uri
      }
      return nil
    }

    private func loadStarterPack(uri: ATProtocolURI) async {
      guard let client = self.appState.atProtoClient else {
        self.state.errorMessage = String(
          localized: "Sign in to view this starter pack.",
          comment: "Error message when unauthenticated viewing starter pack"
        )
        self.state.isLoading = false
        return
      }
      self.state.isLoading = true
      self.state.errorMessage = nil
      defer { self.state.isLoading = false }

      do {
        let (code, output) = try await client.app.bsky.graph.getStarterPack(
          input: .init(starterPack: uri)
        )
        guard !Task.isCancelled else { return }
        guard (200...299).contains(code), let pack = output?.starterPack else {
          self.state.errorMessage = String(
            localized: "Couldn’t load starter pack.",
            comment: "Error message when starter pack request fails"
          )
          return
        }
        if pack.list == nil, self.state.selectedTab == .posts {
          self.state.selectedTab = .people
        }
        self.state.starterPack = pack
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "load starter pack")
      }
    }

    func reconcileContent() {
      if self.state.selectedTab == .posts, let listURI = self.state.starterPack?.list?.uri {
        self.mountDirectFeedIfNeeded(listURI: listURI)
      } else {
        self.mountHostedView()
      }
    }

    private func mountDirectFeedIfNeeded(listURI: ATProtocolURI) {
      self.removeHostedController()
      if self.activeFeedCollectionController == nil {
        let feedType = FetchType.list(listURI)
        let stateManager = FeedStateStore.shared.stateManager(for: feedType, appState: self.appState)
        let viewportState = self.sceneContext.feedViewportStore.state(
          accountDID: self.sceneContext.accountDID,
          feedType: feedType
        )
        let feedVC = FeedCollectionViewControllerIntegrated(
          stateManager: stateManager,
          viewportState: viewportState,
          sceneContext: self.sceneContext,
          navigationPath: self.pathBinding
        )
        self.addChild(feedVC)
        feedVC.view.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(feedVC.view)
        NSLayoutConstraint.activate([
          feedVC.view.topAnchor.constraint(equalTo: self.view.topAnchor),
          feedVC.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          feedVC.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          feedVC.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
        ])
        feedVC.didMove(toParent: self)
        feedVC.view.accessibilityIdentifier = "starterPack.postsFeed"
        self.activeFeedCollectionController = feedVC

        Task { @MainActor [weak stateManager] in
          guard let stateManager else { return }
          if stateManager.posts.isEmpty {
            await stateManager.loadInitialData()
          }
        }
      }
      if let collectionView = self.activeFeedCollectionController?.collectionView {
        self.setShellContentScrollView(collectionView, for: .all)
      }
    }

    private func mountHostedView() {
      self.removeDirectFeedController()
      let rootView: AnyView
      if let pack = self.state.starterPack {
        let section = StarterPackView.HostedSection(tab: self.state.selectedTab, pack: pack) { [weak self] in
          self?.startLoad()
        }
        rootView = AnyView(StarterPackView(uri: pack.uri, path: self.pathBinding, hostedSection: section))
      } else {
        rootView = AnyView(
          StarterPackShortStatusView(
            errorMessage: self.state.errorMessage,
            onRetry: { [weak self] in self?.startLoad() }
          )
        )
      }
      if let hosted = self.hostedContentController {
        hosted.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: rootView
        )
        return
      }
      let hosted = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.addChild(hosted)
      hosted.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(hosted.view)
      NSLayoutConstraint.activate([
        hosted.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        hosted.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        hosted.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        hosted.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      hosted.didMove(toParent: self)
      self.hostedContentController = hosted
    }

    private func removeDirectFeedController() {
      guard let feedVC = self.activeFeedCollectionController else { return }
      feedVC.willMove(toParent: nil)
      feedVC.view.removeFromSuperview()
      feedVC.removeFromParent()
      self.activeFeedCollectionController = nil
      self.setShellContentScrollView(nil, for: .all)
    }

    private func removeHostedController() {
      guard let hosted = self.hostedContentController else { return }
      hosted.willMove(toParent: nil)
      hosted.view.removeFromSuperview()
      hosted.removeFromParent()
      self.hostedContentController = nil
    }
  }

  private struct StarterPackShortStatusView: View {
    let errorMessage: String?
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      if let errorMessage {
        ContentUnavailableView {
          Label {
            Text(
              "Couldn’t Open Starter Pack",
              comment: "Error title when a short starter pack link cannot be resolved."
            )
          } icon: {
            Image(systemName: "exclamationmark.triangle")
              .foregroundStyle(theme.text(.secondary))
          }
        } description: {
          Text(errorMessage)
        } actions: {
          Button {
            onRetry()
          } label: {
            Text("Try Again", comment: "Button retrying opening a starter pack link.")
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProgressView {
          Text("Opening starter pack…", comment: "Progress message while resolving a starter pack link.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
#endif
