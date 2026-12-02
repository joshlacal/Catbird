//
//  CircleDetailView.swift
//  Catbird
//

import SwiftUI
import Petrel
import PetrelCatbird

/// View displaying the feed and details for a single specific Circle Space.
struct CircleDetailView: View {
  let circle: CircleSummary
  @Environment(AppState.self) private var appState
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Binding var path: NavigationPath
  @State private var model: CircleFeedModel?
  @State private var errorMessage: String?
  @State private var showingManagementSheet = false
  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

  init(circle: CircleSummary, path: Binding<NavigationPath>) {
    self.circle = circle
    self._path = path
  }

  var body: some View {
    Group {
      if let model {
        switch model.accessState {
        case .active:
          feedContent(model: model)
        case .expired:
          accessExpiredView(model: model)
        case .removed:
          accessRemovedView
        case .unsupported:
          unsupportedView
        case .needsAuthorization:
          needsAuthorizationView(model: model)
        }
      } else {
        ProgressView("Loading \(circle.name)...")
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(circle.name)
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          showingManagementSheet = true
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Circle settings and members")
        .accessibilityHint("Opens Circle settings, muting, and member controls")
      }
    }
    .sheet(isPresented: $showingManagementSheet) {
      CircleManagementView(circle: circle)
    }
    .task {
      if model == nil {
        let currentDID = appState.userDID
        let newModel = CircleFeedModel(
          service: appState.circleService,
          space: circle.uri,
          accountDID: currentDID,
          activeDIDProvider: { AppStateManager.shared.lifecycle.userDID },
          openerProvider: { [weak appState] in appState?.circlePostOpener() },
          ownerHandleResolver: appState.circleOwnerHandleResolver
        )
        self.model = newModel
        do {
          try await newModel.load()
        } catch {
          let typed = error as? CircleError
          if newModel.accessState == .needsAuthorization {
            if (typed == .authRequired || typed == .notAuthorized),
               !currentDID.isEmpty,
               !authCoordinator.needsAuthorization(for: currentDID) {
              self.errorMessage = CircleManagementCopy.feedConsentNotAccepted
            } else {
              self.errorMessage = nil
            }
          } else {
            self.errorMessage = error.localizedDescription
          }
        }
      }
    }
  }

  // MARK: - Feed Content

  @ViewBuilder
  private func feedContent(model: CircleFeedModel) -> some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        headerView
          .padding()

        Divider()

        if let error = model.error {
          errorBanner(error: error, model: model)
        }

        if model.items.isEmpty && !model.isLoading {
          emptyStateView
            .padding(.top, 40)
        } else {
          ForEach(Array(model.items.enumerated()), id: \.element.post.postURI) { index, item in
            let opened = item.post.postURI.flatMap { model.opened[$0] }
            CircleFeedItemRow(
              item: item,
              opened: opened,
              ownerHandle: model.ownerHandle(for: item.circle),
              path: $path,
              appState: appState
            )
            .id(CircleFeedItemRow.identity(item: item, opened: opened))
            .onAppear {
              if index >= model.items.count - 3 {
                Task {
                  try? await model.loadMore()
                }
              }
            }

            Divider()
          }

          if model.isLoading && !model.items.isEmpty {
            ProgressView()
              .padding()
          }
        }
      }
    }
    .refreshable {
      try? await model.load()
    }
  }

  // MARK: - Header

  private var headerView: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Image(systemName: "person.2.circle.fill")
          .appFont(size: 36)
          .foregroundStyle(Color.accentColor)

        VStack(alignment: .leading, spacing: 2) {
          Text(circle.name)
            .appFont(AppTextRole.title3).fontWeight(.bold)

          Text("Owner: @\(circle.owner.didString())", comment: "Circle owner metadata label — %1$@ is the owner's DID, shown after an @.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }

        Spacer()
      }
    }
  }

  // MARK: - State Views

  private var emptyStateView: some View {
    ContentUnavailableView {
      Label("No Posts Yet", systemImage: "bubble.left.and.bubble.right")
    } description: {
      Text("Posts shared to this Circle will appear here.")
    }
  }

  @ViewBuilder
  private func accessExpiredView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Access Expired", systemImage: "lock.badge.clock")
    } description: {
      Text("Your access to \(circle.name) has expired. Reauthorize to continue.")
    } actions: {
      Button("Reauthorize") {
        Task {
          try? await model.load()
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
    }
  }

  private var accessRemovedView: some View {
    ContentUnavailableView {
      Label("Circle Unavailable", systemImage: "person.crop.circle.badge.xmark")
    } description: {
      Text("Your access to \(circle.name) was removed or the Circle was deleted.")
    }
  }

  @ViewBuilder
  private func needsAuthorizationView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Authorize Circles", systemImage: "lock.shield")
    } description: {
      if let errorMessage {
        Text(errorMessage)
      } else if case .failed(let message) = authCoordinator.state {
        Text(message)
      } else {
        Text(
          "Catbird needs your permission to read your Circles. This approval is separate from signing in."
        )
      }
    } actions: {
      Button("Authorize") {
        Task {
          errorMessage = nil
          let currentDID = appState.userDID
          guard !currentDID.isEmpty, let did = try? DID(didString: currentDID) else { return }
          if authCoordinator.needsAuthorization(for: currentDID) {
            await authCoordinator.authorize(did: did, using: webAuthenticationSession)
          }
          guard !authCoordinator.needsAuthorization(for: currentDID) else { return }
          do {
            try await model.load()
            if model.accessState == .active {
              errorMessage = nil
            }
          } catch {
            let typed = error as? CircleError
            if (typed == .authRequired || typed == .notAuthorized),
               !authCoordinator.needsAuthorization(for: currentDID) {
              errorMessage = CircleManagementCopy.feedConsentNotAccepted
            } else {
              errorMessage = error.localizedDescription
            }
          }
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
      .disabled(authCoordinator.state == .authorizing)
      .accessibilityIdentifier("circles.authorizeAppView")
    }
  }

  private var unsupportedView: some View {
    ContentUnavailableView {
      Label("Circles Unsupported", systemImage: "exclamationmark.triangle")
    } description: {
      Text("This server does not support Spaces protocol for private Circles.")
    }
  }

  @ViewBuilder
  private func errorBanner(error: CircleError, model: CircleFeedModel) -> some View {
    CatbirdNotice(
      tone: .warning,
      message: Text(error.localizedDescription),
      actionTitle: Text("Retry"),
      action: {
        Task {
          try? await model.load()
        }
      }
    )
    .padding(.horizontal)
    .padding(.top, 8)
  }
}
