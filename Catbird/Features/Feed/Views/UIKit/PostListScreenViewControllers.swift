#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Shared Helpers

  @MainActor
  struct PostListHostDependencies {
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
  }

  @MainActor
  enum PostListScreenHostSupport {
    static func mountPostList(
      _ postList: PostListCollectionController,
      in parent: UIViewController & CatbirdShellChildController,
      dependencies: PostListHostDependencies,
      accessibilityIdentifier: String
    ) {
      postList.appState = dependencies.appState
      postList.sceneContext = dependencies.sceneContext
      postList.appStateManager = dependencies.appStateManager
      postList.shellEnvironment = dependencies.shellEnvironment
      postList.isScrollsToTop = true

      parent.addChild(postList)
      postList.view.translatesAutoresizingMaskIntoConstraints = false
      parent.view.addSubview(postList.view)
      NSLayoutConstraint.activate([
        postList.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        postList.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
        postList.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
        postList.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor)
      ])
      postList.didMove(toParent: parent)
      postList.view.accessibilityIdentifier = accessibilityIdentifier
      parent.setShellContentScrollView(postList.collectionView, for: .all)
    }

    static func mountHostedView(
      _ rootView: AnyView,
      in parent: UIViewController & CatbirdShellChildController,
      dependencies: PostListHostDependencies
    ) -> CatbirdHostingController<AnyView> {
      let hosting = CatbirdHostingController(
        appState: dependencies.appState,
        appStateManager: dependencies.appStateManager,
        sceneContext: dependencies.sceneContext,
        shellEnvironment: dependencies.shellEnvironment,
        rootView: rootView
      )
      parent.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = false
      parent.view.addSubview(hosting.view)
      NSLayoutConstraint.activate([
        hosting.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        hosting.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
        hosting.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
        hosting.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor)
      ])
      hosting.didMove(toParent: parent)
      return hosting
    }

    static func postRow(
      post: AppBskyFeedDefs.PostView,
      appState: AppState,
      path: Binding<CatbirdNavigationPath>
    ) -> AnyView {
      AnyView(
        PostListPostRowView(post: post, appState: appState, path: path)
      )
    }
  }

  struct PostListPostRowView: View {
    let post: AppBskyFeedDefs.PostView
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    var body: some View {
      Button {
        path.append(.destination(.post(post.uri)))
      } label: {
        VStack(spacing: 0) {
          PostView(
            post: post,
            grandparentAuthor: nil,
            isParentPost: false,
            isSelectable: false,
            path: $path,
            appState: appState
          )
          .mainContentFrame()
          .padding(.horizontal, Space.xs)
          .padding(.top, Space.md)

          CatbirdHairline(extent: .fullWidth)
            .platformIgnoresSafeArea(.container, edges: .horizontal)
        }
      }
      .buttonStyle(.plain)
    }
  }

  struct PostListFeedPostRowView: View {
    let feedPost: AppBskyFeedDefs.FeedViewPost
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    var body: some View {
      Button {
        path.append(.destination(.post(feedPost.post.uri)))
      } label: {
        VStack(spacing: 0) {
          PostView(
            post: feedPost.post,
            grandparentAuthor: nil,
            isParentPost: false,
            isSelectable: false,
            path: $path,
            appState: appState
          )
          .mainContentFrame()
          .padding(.horizontal, Space.xs)
          .padding(.top, Space.md)

          CatbirdHairline(extent: .fullWidth)
            .platformIgnoresSafeArea(.container, edges: .horizontal)
        }
      }
      .buttonStyle(.plain)
    }
  }

  struct PostListLoadingPlaceholderView: View {
    let message: LocalizedStringResource
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: Space.md) {
        ProgressView()
          .controlSize(.large)
        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  struct PostListErrorPlaceholderView: View {
    let title: LocalizedStringResource
    let message: String
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      ContentUnavailableView {
        Label {
          Text(title)
        } icon: {
          Image(systemName: "exclamationmark.triangle")
            .foregroundStyle(theme.text(.secondary))
        }
      } description: {
        Text(message)
      } actions: {
        Button {
          onRetry()
        } label: {
          Text("Try Again", comment: "Button retrying a failed post list fetch")
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  struct PostListEmptyPlaceholderView: View {
    let systemImage: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    var actionTitle: LocalizedStringResource?
    var onAction: (@MainActor () -> Void)?
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      ContentUnavailableView {
        Label {
          Text(title)
        } icon: {
          Image(systemName: systemImage)
            .foregroundStyle(theme.text(.secondary))
        }
      } description: {
        Text(message)
      } actions: {
        if let actionTitle, let onAction {
          Button {
            onAction()
          } label: {
            Text(actionTitle)
          }
          .buttonStyle(.catbird(.tonal, size: .md))
        }
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  struct HashtagHeaderBarView: View {
    @Binding var sortByRecent: Bool
    let languageFilter: String?
    let onOpenFilter: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: Space.sm) {
        Picker(
          String(localized: "Sort posts", comment: "Segmented control sorting hashtag posts"),
          selection: $sortByRecent
        ) {
          Text("Latest", comment: "Sort option for most recent posts in a hashtag feed").tag(true)
          Text("Top", comment: "Sort option for top posts in a hashtag feed").tag(false)
        }
        .pickerStyle(.segmented)

        if let languageFilter {
          let name = locale.localizedString(forLanguageCode: languageFilter) ?? languageFilter
          CatbirdChip(
            title: Text(String(localized: "Language: \(name)", comment: "Active hashtag language filter chip")),
            systemImage: "line.3.horizontal.decrease",
            isSelected: true
          ) {
            onOpenFilter()
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
  }
#endif
