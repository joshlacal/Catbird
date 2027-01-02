#if os(iOS)
  @testable import Catbird
  import Foundation
  import Nuke
  @testable import Petrel
  import SwiftData
  import Testing
  import UIKit

  @MainActor
  @Suite("Trending topic card fan and OLED", .serialized)
  struct TrendingTopicCardFanTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    private func makeAppState() async throws -> AppState {
      let accountDID = "did:plc:trendingfanfixture"
      let container = try ModelContainer(
        for: AppSettingsModel.self, Preferences.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
      container.mainContext.insert(AppSettingsModel(accountDID: accountDID))
      try container.mainContext.save()
      TestSettingsStores.retain(container)
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://trending-fan.invalid")))
      let appState = AppState(userDID: accountDID, client: client, regulatoryChecker: NoAgePrompt())
      appState.initializePreferencesManager(with: container.mainContext)
      for _ in 0..<150 where !appState.appSettings.canEditPersistedSettings {
        try await Task.sleep(for: .milliseconds(20))
      }
      try #require(appState.appSettings.canEditPersistedSettings)
      appState.appSettings.showTrendingTopics = true
      appState.appSettings.showTrendingVideos = true
      TrendingInterstitialCell.clearSharedCardPoolsForTesting()
      return appState
    }

    private func makeTopic(_ name: String = "Aurora Watch", postCount: Int = 4200) -> AppBskyUnspeccedDefs.TrendView {
      let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
      return .init(
        topic: name.lowercased(),
        displayName: name,
        description: "Night sky photography across the northern hemisphere.",
        link: "/profile/did:plc:trendingfancreator/feed/\(slug)",
        startedAt: ATProtocolDate(date: Date()),
        postCount: postCount,
        status: "hot",
        category: "science",
        actors: []
      )
    }

    private func layOut(
      _ cell: TrendingInterstitialCell,
      content: TrendingFeedContent,
      appState: AppState,
      width: CGFloat = 390
    ) -> CGFloat {
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      cell.configure(.init(content: content, appState: appState, sceneContext: sceneContext))
      let height = cell.systemLayoutSizeFitting(
        CGSize(width: width, height: 0),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      cell.frame = CGRect(x: 0, y: 0, width: width, height: height)
      cell.layoutIfNeeded()
      return height
    }

    private func descendants<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
      view.subviews.flatMap { subview -> [T] in
        (subview.isHidden ? [] : [subview as? T].compactMap { $0 }) + descendants(of: type, in: subview)
      }
    }

    private func makeConfiguredTopicCard(
      appState: AppState,
      mediaCount: Int,
      reduceMotion: Bool = false
    ) throws -> TrendingTopicCardView {
      let trend = makeTopic("Aurora Watch", postCount: 4200)
      let media = try (0..<mediaCount).map { index in
        TrendingTopicPreview.Media(
          id: "still-\(index)",
          url: try #require(URL(string: "https://trending-fan.invalid/still-\(index).jpg"))
        )
      }
      let topicLayout = TrendingInterstitialLayoutInput.Topic(
        categoryName: "Science",
        title: "Aurora Watch",
        description: "Night sky photography across the northern hemisphere.",
        postCountText: "4.2K posts",
        participantCount: 0
      )
      let model = TrendingInterstitialModel.Topic(
        item: .global(trend),
        layout: topicLayout,
        symbol: "sparkles",
        hue: .sky,
        media: media,
        participants: [],
        accessibilityLabel: "Science, Aurora Watch, 4.2K posts"
      )
      let traits = UITraitCollection(displayScale: 3)
      let typography = TrendingInterstitialTypography.resolved(fontManager: appState.fontManager, traits: traits)
      let cardWidth = TrendingInterstitialMetrics.topicCardPreferredWidth
      let contentWidth = cardWidth - 2 * TrendingInterstitialMetrics.topicCardHorizontalPadding
      let measured = TrendingInterstitialLayoutEngine.topicCard(
        topicLayout,
        contentWidth: contentWidth,
        typography: typography
      )
      let size = CGSize(width: cardWidth, height: measured.height)
      let card = TrendingTopicCardView(frame: CGRect(origin: .zero, size: size))
      let images = TrendingTopicImages(appState: appState, displayScale: 3, allowsImageLoading: false)
      card.apply(
        model,
        layout: measured.layout,
        size: size,
        typography: typography,
        isRightToLeft: false,
        reduceMotion: reduceMotion,
        images: images
      )
      return card
    }

    @Test("True Black OLED dark mode suppresses fan card drop shadows while Dim retains them")
    func trueBlackSuppressesFanShadows() async throws {
      let appState = try await makeAppState()
      let card = try makeConfiguredTopicCard(appState: appState, mediaCount: 3)
      card.overrideUserInterfaceStyle = .dark

      card.isTrueBlackDarkMode = true
      #expect(card.fanShadowOpacitiesForTesting == [0, 0, 0])

      card.isTrueBlackDarkMode = false
      #expect(card.fanShadowOpacitiesForTesting.count == 3)
      #expect(card.fanShadowOpacitiesForTesting.allSatisfy { $0 > 0 })
    }

    @Test("Media fan focus updates focused index, exposes VoiceOver custom action, and resets on recycle")
    func fanScrubbingFocusesStillAndExposesVoiceOverAction() async throws {
      let appState = try await makeAppState()
      let card = try makeConfiguredTopicCard(appState: appState, mediaCount: 3)

      let actions = try #require(card.accessibilityCustomActions)
      #expect(actions.contains { $0.name == "Cycle preview photo" })

      card.focusMedia(at: 0, animated: false)
      #expect(card.focusedMediaIndex == 0)

      card.focusMedia(at: 2, animated: false)
      #expect(card.focusedMediaIndex == 2)

      card.prepareForRecycle()
      #expect(card.focusedMediaIndex == nil)
    }

    @Test("TrendingCardControl honors Reduce Motion by suppressing scale on highlight")
    func cardControlReduceMotionSuppressesScale() {
      CatbirdUIMotion.updateAccessibilityPolicy(.init(reduceMotion: true))
      defer { CatbirdUIMotion.resetAccessibilityPolicy() }

      let control = TrendingCardControl(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
      control.isHighlighted = true
      #expect(control.transform == .identity)
      #expect(control.alpha < 1)

      control.resetHighlightAppearance()
      #expect(control.transform == .identity)
      #expect(control.alpha == 1)
    }

    @Test("Fan scrub gesture gates horizontal fan drags, preserves outer scrolling, and survives reuse")
    func fanScrubGestureDelegateAndReuse() async throws {
      let appState = try await makeAppState()
      let card = try makeConfiguredTopicCard(appState: appState, mediaCount: 3)
      #expect(card.fanScrubGesture.delegate === card)

      let carouselScrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
      let feedScrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
      feedScrollView.addSubview(carouselScrollView)
      carouselScrollView.addSubview(card)

      let insideFan = CGPoint(x: card.fanFrameForTesting.midX, y: card.fanFrameForTesting.midY)
      let outsideFan = CGPoint(x: 8, y: 8)
      let horizontalVelocity = CGPoint(x: 240, y: 12)
      let verticalVelocity = CGPoint(x: 12, y: 240)

      #expect(card.shouldBeginFanScrub(at: insideFan, velocity: horizontalVelocity))
      #expect(!card.shouldBeginFanScrub(at: outsideFan, velocity: horizontalVelocity))
      #expect(!card.shouldBeginFanScrub(at: insideFan, velocity: verticalVelocity))

      #expect(
        card.gestureRecognizer(card.fanScrubGesture, shouldBeRequiredToFailBy: carouselScrollView.panGestureRecognizer)
      )
      #expect(
        !card.gestureRecognizer(card.fanScrubGesture, shouldBeRequiredToFailBy: feedScrollView.panGestureRecognizer)
      )

      card.prepareForRecycle()
      card.removeFromSuperview()
      #expect(
        !card.gestureRecognizer(card.fanScrubGesture, shouldBeRequiredToFailBy: carouselScrollView.panGestureRecognizer)
      )

      let singleMediaCard = try makeConfiguredTopicCard(appState: appState, mediaCount: 1)
      carouselScrollView.addSubview(singleMediaCard)
      #expect(!singleMediaCard.shouldBeginFanScrub(at: insideFan, velocity: horizontalVelocity))
      #expect(
        !singleMediaCard.gestureRecognizer(
          singleMediaCard.fanScrubGesture,
          shouldBeRequiredToFailBy: carouselScrollView.panGestureRecognizer
        )
      )

      let cell = TrendingInterstitialCell(frame: .zero)
      let first = TrendingFeedContent(trends: [makeTopic("First Topic")], videos: [])
      _ = layOut(cell, content: first, appState: appState)
      cell.prepareForReuse()
      let second = TrendingFeedContent(trends: [makeTopic("Second Topic")], videos: [])
      _ = layOut(cell, content: second, appState: appState)
      let reusedCard = try #require(descendants(of: TrendingTopicCardView.self, in: cell).first)
      #expect(reusedCard.fanScrubGesture.delegate === reusedCard)
      #expect(
        !reusedCard.gestureRecognizer(
          reusedCard.fanScrubGesture,
          shouldBeRequiredToFailBy: feedScrollView.panGestureRecognizer
        )
      )
    }
  }
#endif
