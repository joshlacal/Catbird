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
struct FeedCollectionViewIntegrated: UIViewControllerRepresentable {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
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
          feedType: stateManager.currentFeedType),
            sceneContext: sceneContext,
            navigationPath: $navigationPath,
            onScrollOffsetChanged: onScrollOffsetChanged
        )
        // Initial header presence will be applied in viewDidLoad
      controller.updateScenePhase(scenePhase)
        
        return controller
    }
    
    func updateUIViewController(_ controller: FeedCollectionViewControllerIntegrated, context: Context) {
      controller.updateScenePhase(scenePhase)
        controller.updateSceneContext(sceneContext)
        // Account data and scene viewport must be rebound together so outgoing
        // geometry is never saved into a different window or feed.
        let viewport = sceneContext.feedViewportStore.state(
            accountDID: sceneContext.accountDID,
        feedType: stateManager.currentFeedType)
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
struct FeedCollectionViewIntegrated: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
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
        return true
        #else
        return false
        #endif
    }
}

#if os(iOS)
// MARK: - Drop-in Replacement

/// Drop-in replacement for existing FeedCollectionView usage
struct FeedCollectionViewWrapper: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.displayScale) private var displayScale
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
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
#endif

// MARK: - Legacy Support

#if os(iOS)
/// Legacy fallback - uses the integrated controller for all iOS versions
struct FeedCollectionViewLegacy: UIViewControllerRepresentable {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    
    func makeUIViewController(context: Context) -> FeedCollectionViewControllerIntegrated {
      let controller = FeedCollectionViewControllerIntegrated(
        stateManager: stateManager,
        viewportState: sceneContext.feedViewportStore.state(
          accountDID: sceneContext.accountDID,
          feedType: stateManager.currentFeedType),
        sceneContext: sceneContext,
        navigationPath: $navigationPath,
        onScrollOffsetChanged: onScrollOffsetChanged)
      controller.updateScenePhase(scenePhase)
      return controller
    }
    
    func updateUIViewController(_ controller: FeedCollectionViewControllerIntegrated, context: Context) {
      controller.updateScenePhase(scenePhase)
        controller.updateSceneContext(sceneContext)
        controller.updateStateManager(stateManager, viewportState: sceneContext.feedViewportStore.state(
            accountDID: sceneContext.accountDID,
          feedType: stateManager.currentFeedType))
    }
}
#else
/// macOS stub for FeedCollectionViewLegacy
struct FeedCollectionViewLegacy: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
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
