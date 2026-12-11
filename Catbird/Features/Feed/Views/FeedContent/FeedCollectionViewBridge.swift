//
//  FeedCollectionViewBridge.swift
//  Catbird
//
//  Bridge to seamlessly integrate the optimized feed controller with existing SwiftUI views
//

import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import os

#if os(iOS)
/// SwiftUI wrapper for the integrated feed collection view controller
@available(iOS 16.0, *)
struct FeedCollectionViewIntegrated: UIViewControllerRepresentable {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    var headerView: AnyView?
    var trendingContent: TrendingFeedContent
    
    final class Coordinator {
        var lastHeaderPresent: Bool = false
    }
    
    func makeCoordinator() -> Coordinator { Coordinator() }
    
    private let logger = Logger(subsystem: "blue.catbird", category: "FeedCollectionBridge")
    
    func makeUIViewController(context: Context) -> FeedCollectionViewControllerIntegrated {
        logger.debug("🏗️ Creating integrated feed controller")
        
        let controller = FeedCollectionViewControllerIntegrated(
            stateManager: stateManager,
            viewportState: sceneContext.feedViewportStore.state(
                accountDID: sceneContext.accountDID,
                feedIdentifier: stateManager.currentFeedType.identifier),
            sceneContext: sceneContext,
            navigationPath: $navigationPath,
            onScrollOffsetChanged: onScrollOffsetChanged
        )
        // Initial header presence will be applied in viewDidLoad
        
        return controller
    }
    
    func updateUIViewController(_ controller: FeedCollectionViewControllerIntegrated, context: Context) {
        controller.updateSceneContext(sceneContext)
        // Account data and scene viewport must be rebound together so outgoing
        // geometry is never saved into a different window or feed.
        let viewport = sceneContext.feedViewportStore.state(
            accountDID: sceneContext.accountDID,
            feedIdentifier: stateManager.currentFeedType.identifier)
        controller.updateStateManager(stateManager, viewportState: viewport)
        // Update header only when presence changes
        let present = (headerView != nil)
        if present != context.coordinator.lastHeaderPresent {
            controller.setHeaderView(headerView)
            context.coordinator.lastHeaderPresent = present
        }
        controller.setTrendingContent(trendingContent)
        
        // Theme updates are handled by the UIKitStateObserver<ThemeManager> in the controller
        // No need to force theme updates here - they happen automatically when theme properties change
    }
}

#else
/// macOS stub for FeedCollectionViewIntegrated
@available(macOS 13.0, *)
struct FeedCollectionViewIntegrated: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    
    var body: some View {
        VStack(spacing: Space.xs) {
            Text("Feed collection view not available on macOS")
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.secondary))
            Text("Using fallback SwiftUI implementation")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.tertiary))
        }
    }
}
#endif

// MARK: - Controller Configuration

/// Configuration for feed controller features
struct FeedControllerConfiguration {
    /// Whether UIUpdateLink optimizations are available (iOS 18+ native, not Mac Catalyst)
    static var hasUIUpdateLinkSupport: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *) {
            return true
        }
        #endif
        return false
    }
}



#if os(iOS)
// MARK: - Drop-in Replacement

/// Drop-in replacement for existing FeedCollectionView usage
@available(iOS 16.0, *)
struct FeedCollectionViewWrapper: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.displayScale) private var displayScale
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    var headerView: AnyView? = nil

    private var trendingRequestID: String {
        let appState = stateManager.appState
        return "\(appState.userDID ?? "")|\(stateManager.currentFeedType.identifier)|\(appState.appSettings.showTrendingTopics)|\(appState.appSettings.showTrendingVideos)"
    }
    
    var body: some View {
        FeedCollectionViewIntegrated(
            stateManager: stateManager,
            navigationPath: $navigationPath,
            onScrollOffsetChanged: onScrollOffsetChanged,
            headerView: headerView,
            trendingContent: stateManager.trendingContent(for: trendingRequestID)
        )
        .catalystPlainButtons()
        .task(id: trendingRequestID) {
            await stateManager.loadTrendingIfNeeded(requestID: trendingRequestID, displayScale: displayScale)
        }
        .onDisappear { stateManager.appState.cancelTopicPreviewPrefetch(owner: .timeline) }
    }
}
#else
// MARK: - macOS Implementation

/// macOS implementation using native SwiftUI List with themed canvas and menu-bar refresh support.
@available(macOS 13.0, *)
struct FeedCollectionViewWrapper: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.displayScale) private var displayScale
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    var headerView: AnyView? = nil

    @State private var isManualRefreshing = false

    private var showsNewPostsIndicator: Bool {
        stateManager.hasNewPosts && stateManager.newPostsCount > 0 && stateManager.isScrolledAwayFromTop
    }

    var body: some View {
        VStack(spacing: 0) {
            if stateManager.contentState == .error {
                ContentUnavailableStateView(
                    title: String(localized: "Couldn’t Load Feed", comment: "Empty state title when loading a feed fails"),
                    description: stateManager.feedLoadError.flatMap {
                        UserFacingError.message(
                            for: $0,
                            action: String(localized: "load this feed", comment: "Action phrase for error message when loading a feed fails")
                        )
                    } ?? String(localized: "Couldn’t load this feed. Try again.", comment: "Fallback error message when loading a feed fails"),
                    systemImage: "wifi.exclamationmark",
                    actionTitle: String(localized: "Try Again", comment: "Button to retry loading a failed feed")
                ) {
                    Task { await stateManager.retry() }
                }
            } else if stateManager.contentState == .loading {
                // Includes the interval before the initial task starts.
                LoadingStateView(
                    message: String(localized: "Loading feed…", comment: "Status message shown while loading a feed")
                )
            } else if stateManager.contentState == .filteredEmpty {
                FilteredEmptyFeedStateView(
                    onEditFilters: {
                        sceneContext.presentSettings(.followingFeed)
                    },
                    onClearQuickFilters: {
                        Task { await stateManager.clearQuickFiltersAndReload() }
                    }
                )
            } else if stateManager.contentState == .empty {
                // A successful request established an empty feed.
                if stateManager.currentFeedType == .timeline {
                    ContentUnavailableStateView.emptyFollowingFeed {
                        // Switch to the Search section to discover people
                        sceneContext.navigationManager.tabSelection?(1)
                    }
                } else {
                    ContentUnavailableStateView.emptyFeed(
                        feedName: stateManager.currentFeedType.displayName
                    ) {
                        // Refresh action for non-timeline feeds
                        Task { await performManualRefresh() }
                    }
                }
            } else {
                // Content list wrapped in ScrollViewReader so NewPostsIndicator can jump to the first post.
                ScrollViewReader { proxy in
                    List {
                        if let headerView {
                            headerView
                                .catbirdMeasure(.feed)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }

                        ForEach(stateManager.posts, id: \.id) { cachedPost in
                            let isFirstPost = cachedPost.id == stateManager.posts.first?.id
                            FeedPostRow(
                                viewModel: stateManager.viewModel(for: cachedPost),
                                navigationPath: $navigationPath,
                                feedTypeIdentifier: stateManager.currentFeedType.identifier
                            )
                            .environment(\.feedInteractionTarget, stateManager.feedInteractionTarget)
                            .catbirdMeasure(.feed)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .onAppear {
                                if isFirstPost {
                                    stateManager.updateScrollPosition(distanceFromTop: 0)
                                }
                                // Trigger load more when nearing end (last 5 items)
                                if let lastIndex = stateManager.posts.lastIndex(where: { $0.id == cachedPost.id }),
                                   lastIndex >= stateManager.posts.count - 5,
                                   !stateManager.isLoading {
                                    Task {
                                        await stateManager.loadMore()
                                    }
                                }
                            }
                            .onDisappear {
                                if isFirstPost && stateManager.posts.count > 1 {
                                    stateManager.updateScrollPosition(
                                        distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 1
                                    )
                                }
                            }
                        }

                        if stateManager.isLoading {
                            HStack(spacing: Space.sm) {
                                Spacer()
                                ProgressView("Loading more…")
                                    .appFont(AppTextRole.footnote)
                                    .foregroundStyle(theme.text(.secondary))
                                Spacer()
                            }
                            .catbirdMeasure(.feed)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .padding(.vertical, Space.sm)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(theme.surface(.canvas))
                    .contentMargins(.top, Space.sm, for: .scrollContent)
                    .refreshable {
                        stateManager.clearNewPostsIndicator()
                        await stateManager.refreshUserInitiated(displayScale: displayScale)
                    }
                    .overlay(alignment: .top) {
                        if showsNewPostsIndicator {
                            NewPostsIndicator(
                                newPostsCount: stateManager.newPostsCount,
                                authorAvatars: stateManager.newPostsAuthorAvatars,
                                onActivate: {
                                    stateManager.clearNewPostsIndicator()
                                    if let firstID = stateManager.posts.first?.id {
                                        Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
                                            proxy.scrollTo(firstID, anchor: .top)
                                        }
                                    }
                                    Task { await performManualRefresh() }
                                },
                                onDismiss: {
                                    stateManager.dismissNewPostsIndicator()
                                }
                            )
                            .padding(.top, Space.sm)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface(.canvas))
        .catalystPlainButtons()
        .onReceive(NotificationCenter.default.publisher(for: .macOSRefreshActiveContent)) { notification in
            guard MacOSRefreshScope.matches(notification, sceneID: sceneContext.sceneID) else { return }
            Task { await performManualRefresh() }
        }
        .task {
            // Always try to load initial data if posts are empty
            if stateManager.posts.isEmpty {
                await stateManager.loadInitialData()
            }
        }
    }

    @MainActor
    private func performManualRefresh() async {
        guard !isManualRefreshing else { return }
        isManualRefreshing = true
        defer { isManualRefreshing = false }
        stateManager.clearNewPostsIndicator()
        await stateManager.refreshUserInitiated(displayScale: displayScale)
    }
}
#endif

// MARK: - Legacy Support

#if os(iOS)
/// Legacy fallback - uses the integrated controller for all iOS versions
@available(iOS 16.0, *)
struct FeedCollectionViewLegacy: UIViewControllerRepresentable {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    
    func makeUIViewController(context: Context) -> FeedCollectionViewControllerIntegrated {
        // Use integrated controller as the only implementation
        FeedCollectionViewControllerIntegrated(
            stateManager: stateManager,
            viewportState: sceneContext.feedViewportStore.state(
                accountDID: sceneContext.accountDID,
                feedIdentifier: stateManager.currentFeedType.identifier),
            sceneContext: sceneContext,
            navigationPath: $navigationPath,
            onScrollOffsetChanged: onScrollOffsetChanged
        )
    }
    
    func updateUIViewController(_ controller: FeedCollectionViewControllerIntegrated, context: Context) {
        controller.updateSceneContext(sceneContext)
        controller.updateStateManager(stateManager, viewportState: sceneContext.feedViewportStore.state(
            accountDID: sceneContext.accountDID,
            feedIdentifier: stateManager.currentFeedType.identifier))
    }
}
#else
/// macOS stub for FeedCollectionViewLegacy
@available(macOS 13.0, *)
struct FeedCollectionViewLegacy: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: NavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    
    var body: some View {
        VStack(spacing: Space.xs) {
            Text("Legacy feed collection view not available on macOS")
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.secondary))
            Text("Using fallback SwiftUI implementation")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.tertiary))
        }
    }
}
#endif
