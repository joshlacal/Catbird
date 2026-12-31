#if DEBUG
  import Petrel
  import SwiftData
  import SwiftUI

  /// Enter the production Top results host with an isolated, already-committed
  /// query. Committing through the keyboard would write the shared recent list.
  struct CommunitySearchHarness: View {
    private static let method = "app.bsky.feed.searchPostsV2"
    private static let query = "interior"

    static func client(
      for screen: String, arguments: [String], offline: Bool, injected: ATProtoClient?, example: HydratedSamplePost?
    ) async throws -> ATProtoClient {
      let responses: [String: Data]
      if screen == CommunityNativeExampleFixture.screen {
        guard injected == nil else { throw URLError(.unsupportedURL) }
        responses = try CommunityNativeExampleFixture.responses(for: example)
      } else if let injected {
        return injected
      } else if let body = try searchResponse(for: screen) {
        responses = [method: body]
      } else {
        // Ordinary offline beats need no transport. Petrel rejects this scheme before DNS.
        let base = offline ? "catbird-test://showcase.invalid" : "https://public.api.bsky.app"
        guard let url = URL(string: base) else { throw URLError(.badURL) }
        return await ATProtoClient(baseURL: url)
      }
      // Petrel validates the destination before dispatching to URLProtocol.
      // Match the other offline UIKit fixtures so no DNS lookup is needed.
      guard arguments.contains("--intel-offline"),
        !arguments.contains(where: { $0.hasPrefix("--intel-origin=") || $0.hasPrefix("--intel-debug-viewer-did=") }),
        let url = URL(string: "https://127.0.0.1")
      else { throw URLError(.unsupportedURL) }
      return try await OfflineFixtureURLProtocol.withNetworkTestHook(
        strict: true, customResponses: responses
      ) {
        await ATProtoClient(baseURL: url)
      }
    }

    private static func searchResponse(for screen: String) throws -> Data? {
      switch screen {
      case "search-empty":
        return Data(#"{"posts":[],"hitsTotal":0}"#.utf8)
      case "search-failure":
        // Exercise Petrel's decoding failure and the search model's error handling.
        return Data(#"{"posts":false}"#.utf8)
      case "search-populated":
        let timestamp = Date.now.ISO8601Format()
        let author = "did:plc:interiordesignfixtureabc"
        let post: [String: Any] = [
          "uri": "at://\(author)/app.bsky.feed.post/studio",
          "cid": CID.fromDAGCBOR(Data("interior-search".utf8)).string,
          "author": ["did": author, "handle": "studio.example", "displayName": "Oak Studio"],
          "record": [
            "$type": "app.bsky.feed.post", "text": "An interior with oak shelves.", "createdAt": timestamp
          ],
          "indexedAt": timestamp, "replyCount": 0, "repostCount": 0, "likeCount": 0
        ]
        let response: [String: Any] = ["posts": [post], "hitsTotal": 1]
        return try JSONSerialization.data(withJSONObject: response)
      default:
        return nil
      }
    }

    #if os(iOS)
      @Environment(AppState.self) private var appState
      @Environment(SceneNavigationContext.self) private var scene
      @Environment(\.communityServiceOverride) private var service
      @Environment(\.self) private var environment
      // periphery:ignore - bound via projected value in SwiftUI view body.
      @State private var path = CatbirdNavigationPath()
      @State private var controller: SearchViewController?
      @State private var failed = false

      var body: some View {
        NavigationStack(path: $path) {
          Group {
            if let controller {
              SearchHost(controller: controller)
            } else if failed {
              CatbirdNotice(tone: .danger, message: "The offline search could not run.")
                .accessibilityIdentifier("intel.fixture.failure")
            } else {
              BirdSpinner()
            }
          }
          .navigationTitle("Search")
          .modifier(CatbirdRouteDestinationModifier(appState: appState, path: $path))
        }
        .task { await prepare() }
      }

      private func prepare() async {
        guard controller == nil else { return }
        guard let service, let client = appState.atProtoClient else {
          failed = true
          return
        }
        let shell = CatbirdShellEnvironment()
        shell.update(
          from: environment, modelContext: environment.modelContext,
          composeOverlayActions: environment.mainComposeOverlayActions ?? shell.composeOverlayActions)
        let search = SearchViewController(
          appState: appState, appStateManager: .shared, sceneContext: scene,
          shellEnvironment: shell, pathBinding: $path)
        search.communityFixtureService = service
        search.setSearchBarText(Self.query)
        search.bridgeState.searchText = Self.query
        let model = search.viewModel
        model.searchQuery = Self.query
        model.searchState = .results
        model.isCommittedSearch = true
        await model.refreshSearch(client: client, displayScale: environment.displayScale)
        guard !Task.isCancelled else { return }
        // No empty initial state can satisfy the UI test without the real request.
        guard model.selectedContentType == .top, !model.isSearchInFlight,
          OfflineFixtureURLProtocol.recordedRequests.contains(where: { Self.matches($0) })
        else {
          failed = true
          return
        }
        if !model.postResults.isEmpty {
          // The collection header is hosted in a separate UIKit cell. Start the
          // shared lookup with the offline service before that cell requests it.
          guard let request = CommunitySearchRequest(search: model, appState: appState) else {
            failed = true
            return
          }
          search.bridgeState.communitySearch.load(
            request, service: service, isActive: appState.communityAccessCheck(for: request.viewerDID))
        }
        controller = search
      }

      private static func matches(_ request: OfflineFixtureURLProtocol.RecordedRequest) -> Bool {
        guard request.method == "GET", request.handled, request.reason == "xrpc:\(method)",
          let items = URLComponents(string: request.url)?.queryItems
        else { return false }
        return items.contains { $0.name == "query" && $0.value == query }
      }

      private struct SearchHost: UIViewControllerRepresentable {
        let controller: SearchViewController

        func makeUIViewController(context: Context) -> SearchViewController { controller }

        func updateUIViewController(_ controller: SearchViewController, context: Context) {
          let shell = controller.shellEnvironment
          shell.update(
            from: context.environment, modelContext: context.environment.modelContext,
            composeOverlayActions: context.environment.mainComposeOverlayActions ?? shell.composeOverlayActions)
        }
      }
    #else
      var body: some View {
        CatbirdNotice(tone: .warning, message: "The UIKit search fixture requires iOS.")
      }
    #endif
  }
#endif
