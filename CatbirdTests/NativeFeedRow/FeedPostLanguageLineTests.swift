#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// The language name and "Translate from" button under a native post: the space they take, which must
  /// be the SwiftUI row's, and what a tap does.
  @MainActor
  @Suite("Feed post language line")
  struct FeedPostLanguageLineTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    private static let width: CGFloat = 402
    private static let french = "Bonjour tout le monde, je suis très content de vous retrouver ce matin."
    private static let norwegian = "God morgen alle sammen, jeg er veldig glad for å se dere igjen i dag."

    private static func line(
      _ text: String, translates: Bool, typography: FeedRowTypography
    ) -> NativeFeedRowLanguageLineContent {
      NativeFeedRowLanguageLineContent(
        text: text, offersTranslation: translates, typography: typography, color: .label)
    }

    /// A row for `text`, with `line` under it. `linked` makes the whole text one link.
    private static func content(
      text: String, line: NativeFeedRowLanguageLineContent?, postKey: String, linked: Bool = false
    ) throws -> NativeFeedRowContent {
      let base = try NativeFeedRowTestFactory.content(text: text, postKey: postKey)
      let postText = NSMutableAttributedString(attributedString: base.text)
      if linked {
        let url = try #require(URL(string: "https://example.com"))
        postText.addAttribute(.feedLink, value: url, range: NSRange(location: 0, length: postText.length))
      }
      let input = FeedRowLayoutInput(
        postID: postKey, width: width, typography: NativeFeedRowTestFactory.typography(contentSize: .large),
        displayName: base.displayName, handle: base.handle, timeText: base.timeText,
        verificationSymbol: nil, text: postText, contentSignature: try FeedRowTestPosts.signature(),
        displayScale: 3, languageLine: line?.layoutInput)
      return NativeFeedRowContent(
        postBox: base.postBox, postID: postKey, layout: FeedRowLayoutEngine.layout(input), text: postText,
        displayName: base.displayName, handle: base.handle, timeText: base.timeText,
        timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
        actionBarState: base.actionBarState, metadataColor: base.metadataColor,
        actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, languageLine: line)
    }

    @Test("The line sits between the text and the action bar", arguments: [true, false])
    func lineSitsUnderText(translates: Bool) throws {
      let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
      let plain = try Self.content(text: Self.french, line: nil, postKey: "plain").layout
      let lined = try Self.content(
        text: Self.french, line: Self.line("French", translates: translates, typography: typography),
        postKey: "lined"
      ).layout
      let frame = try #require(lined.languageLineFrame)
      #expect(plain.languageLineFrame == nil)
      #expect(lined.textFrame == plain.textFrame)
      #expect(frame.minX == lined.textFrame.minX)
      #expect(frame.minY > lined.textFrame.maxY)
      #expect(frame.maxY < lined.actionBarFrame.minY)
      let added = lined.actionBarFrame.minY - plain.actionBarFrame.minY
      #expect(added > frame.height)
      #expect(abs((lined.height - plain.height) - added) < 1)
    }

    @Test("A post with no text shows no line")
    func emptyTextHasNoLine() throws {
      let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
      let layout = try Self.content(
        text: "", line: Self.line("French", translates: false, typography: typography), postKey: "empty"
      ).layout
      #expect(layout.languageLineFrame == nil)
    }

    @Test("A translated post stacks the original words, the button and an error without overlap")
    func translationPartsStack() async throws {
      let context = try await Self.coordinatorContext(contentSize: .large)
      defer { context.tearDown() }
      let cached = try FeedRowTestPosts.cachedPost(text: Self.french, langs: ["fr"], postKey: "stack")
      let line = try #require(try context.content(of: cached, width: Self.width).languageLine)
      let typography = try #require(context.coordinator.typography)
      let colors = NativeFeedRowCoordinator.RowColors(
        themeManager: context.appState.themeManager, increaseContrast: false)
      func show(_ phase: FeedPostTranslator.Phase) -> (FeedPostLanguageLineView, NativeFeedRowLanguageLineContent) {
        let shown = line.showing(phase, original: Self.french, from: "fr", typography: typography, colors: colors)
        let layout = FeedRowLayoutEngine.languageLineLayout(
          shown.layoutInput, width: Self.width, typography: typography, scale: 3)
        let view = FeedPostLanguageLineView(frame: CGRect(x: 0, y: 0, width: Self.width, height: layout.height))
        view.configure(shown, typography: typography)
        view.layoutIfNeeded()
        return (view, shown)
      }

      let (translated, translatedContent) = show(.translated("Good morning everyone."))
      let original = try #require(translated.originalLabelForTesting)
      #expect(original.text == Self.french)
      #expect(translated.iconViewForTesting.frame.minY > original.frame.maxY)
      #expect(translated.iconViewForTesting.frame.maxY <= translated.bounds.maxY)
      #expect(translated.accessibilityLabel == "Show original")
      #expect(translated.accessibilityValue == Self.french)
      #expect(translatedContent.layoutInput.translatedText?.string == "Good morning everyone.")

      let (failed, _) = show(.failed("Try again later."))
      let error = try #require(failed.errorViewForTesting)
      #expect(error.frame.minY > failed.iconViewForTesting.frame.maxY)
      #expect(error.frame.maxY <= failed.bounds.maxY)
      #expect(error.retryButton.frame.maxY < error.bounds.maxY)
      #expect(failed.isUserInteractionEnabled)

      let (running, runningContent) = show(.translating)
      #expect(!running.isUserInteractionEnabled)
      #expect(!running.iconViewForTesting.isHidden)

      // The same view shows a plain line again, as a reused cell does.
      translated.configure(runningContent, typography: typography)
      #expect(original.isHidden)
      failed.configure(runningContent, typography: typography)
      #expect(error.isHidden)
      #expect(failed.isAccessibilityElement)
      #expect(failed.accessibilityElements == nil)
    }

    // MARK: - Against the SwiftUI row

    private struct ParityCase: CustomTestStringConvertible, Sendable {
      let name: String
      let text: String
      let language: String
      var width: CGFloat = 402
      var contentSize = UIContentSizeCategory.large
      var dynamicTypeSize = DynamicTypeSize.large

      var testDescription: String { name }

      static let all: [ParityCase] = [
        ParityCase(name: "translate", text: french, language: "fr"),
        ParityCase(name: "label", text: "ok", language: "fr"),
        ParityCase(name: "two paragraphs", text: french + "\n" + french, language: "fr"),
        ParityCase(
          name: "translate, large text", text: french, language: "fr", width: 320,
          contentSize: .accessibilityMedium, dynamicTypeSize: .accessibility1),
        ParityCase(
          name: "wrapped translate, large text", text: norwegian, language: "nb", width: 320,
          contentSize: .accessibilityMedium, dynamicTypeSize: .accessibility1),
        ParityCase(
          name: "label, large text", text: "ok", language: "fr", width: 320,
          contentSize: .accessibilityMedium, dynamicTypeSize: .accessibility1)
      ]
    }

    #if DEBUG
      /// `Post` pads its text and the line; the native frames leave that padding out.
      @Test("The text and the line are as tall as SwiftUI's Post draws them", arguments: ParityCase.all)
      private func heightMatchesHostedPost(parity: ParityCase) async throws {
        let previousOverride = FontManager.overrideContentSizeCategory
        FontManager.overrideContentSizeCategory = parity.contentSize
        AppUIFont.clearCache()
        defer {
          FontManager.overrideContentSizeCategory = previousOverride
          AppUIFont.clearCache()
        }
        let cached = try FeedRowTestPosts.cachedPost(text: parity.text, langs: [parity.language], postKey: "parity")
        let context = try await Self.coordinatorContext(contentSize: parity.contentSize)
        defer { context.tearDown() }
        let layout = try context.content(of: cached, width: parity.width).layout
        let line = try #require(layout.languageLineFrame)

        let post = try #require(try cached.feedViewPost.post.record.decoded(AppBskyFeedPost.self))
        let inset = FeedRowMetrics.textHorizontal
        let host = UIHostingController(
          rootView: Post(post: post, isSelectable: false, path: .constant(CatbirdNavigationPath()))
            .environment(context.appState)
            .environment(context.sceneContext)
            .environment(\.fontManager, context.appState.fontManager)
            .environment(\.dynamicTypeSize, parity.dynamicTypeSize)
            .fixedSize(horizontal: false, vertical: true))
        let hosted = host.sizeThatFits(
          in: CGSize(width: layout.textFrame.width + inset * 2, height: .greatestFiniteMagnitude)
        ).height
        let native = inset + line.maxY - layout.textFrame.minY
        #expect(abs(hosted - native) < 0.5, "native \(native) hosted \(hosted)")
      }
    #endif

    @Test("A parent post above a reply carries its own line")
    func parentPostHasItsLine() async throws {
      let cached = try FeedRowTestPosts.cachedPost(
        text: "Good morning everyone, I am very happy to see you all again today.", langs: ["en"],
        asReply: true, replyParentText: Self.french, replyParentLangs: ["fr"], postKey: "parent-line")
      let context = try await Self.coordinatorContext(contentSize: .large)
      defer { context.tearDown() }
      let content = try context.content(of: cached, width: Self.width)
      #expect(content.languageLine == nil)
      #expect(content.layout.languageLineFrame == nil)
      #expect(content.parentPost?.languageLine?.offersTranslation == true)
      let parent = try #require(content.layout.parentPostLayout)
      let line = try #require(parent.languageLineFrame)
      #expect(line.minY > parent.textFrame.maxY)
      #expect(line.maxY < parent.actionBarFrame.minY)

      let typography = try #require(context.coordinator.typography)
      var asked: [(postID: String, section: FeedRowSection)] = []
      let actions = NativeFeedRowActions(
        openPost: { _ in }, openProfile: { _ in }, openLink: { _ in },
        actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions }, optionsMenu: { _ in [] },
        layoutWidthChanged: { _, _ in }, translateForRow: { asked.append(($0, $1)) })
      let cell = NativeFeedPostCell(frame: .zero)
      configure(cell, content, typography: typography, actions: actions)
      let view = try #require(cell.parentSectionViewForTesting?.languageLineViewForTesting)
      #expect(!view.isHidden)
      #expect(cell.languageLineViewForTesting?.isHidden != false)
      #expect(view.accessibilityActivate())
      #expect(asked.map(\.section) == [.parent])
      #expect(asked.first?.postID == cached.id)
    }

    /// A coordinator that decides and prepares rows as the feed does.
    @MainActor
    private struct CoordinatorContext {
      let appState: AppState
      let sceneContext: SceneNavigationContext
      let coordinator: NativeFeedRowCoordinator
      let traits: UITraitCollection

      func content(of post: CachedFeedViewPost, width: CGFloat) throws -> NativeFeedRowContent {
        let byID = [post.id: post]
        coordinator.beginSnapshot(
          posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: traits)
        coordinator.didApplySnapshot()
        let row = try #require(coordinator.nativeRow(forPostID: post.id))
        return try #require(coordinator.content(for: row, width: width))
      }

      func tearDown() {
        sceneContext.invalidate()
        appState.cleanup()
      }
    }

    private static func coordinatorContext(contentSize: UIContentSizeCategory) async throws -> CoordinatorContext {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://language-line.invalid")))
      let appState = AppState(userDID: "did:plc:languageline", client: client, regulatoryChecker: NoAgePrompt())
      appState.appSettings.showLanguageIndicators = true
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let coordinator = NativeFeedRowCoordinator(
        navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext)
      let scale =
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 3
      let traits = UITraitCollection { traits in
        traits.displayScale = scale
        traits.preferredContentSizeCategory = contentSize
      }
      return CoordinatorContext(
        appState: appState, sceneContext: sceneContext, coordinator: coordinator, traits: traits)
    }
  }

  // MARK: - Tapping

  extension FeedPostLanguageLineTests {
    @Test("Tapping Translate from asks for that row; the plain name takes no touches")
    func tapAsksForTranslation() throws {
      let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
      var asked: [(postID: String, section: FeedRowSection)] = []
      let actions = NativeFeedRowActions(
        openPost: { _ in }, openProfile: { _ in }, openLink: { _ in },
        actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions }, optionsMenu: { _ in [] },
        layoutWidthChanged: { _, _ in }, translateForRow: { asked.append(($0, $1)) })
      let cell = NativeFeedPostCell(frame: .zero)

      let translate = try Self.content(
        text: Self.french, line: Self.line("Translate from French", translates: true, typography: typography),
        postKey: "tap")
      configure(cell, translate, typography: typography, actions: actions)
      let view = try #require(cell.languageLineViewForTesting)
      let frame = try #require(translate.layout.languageLineFrame)
      #expect(!view.isHidden)
      #expect(view.accessibilityTraits.contains(.button))
      #expect(view.accessibilityLabel == "Translate from French")
      #expect(!view.iconViewForTesting.isHidden)
      #expect(cell.contentView.hitTest(CGPoint(x: frame.minX + 20, y: frame.midY), with: nil) === view)
      #expect(view.accessibilityActivate())
      #expect(asked.map(\.postID) == ["tap"])
      #expect(asked.first?.section == .main)

      let label = try Self.content(
        text: "ok", line: Self.line("French", translates: false, typography: typography), postKey: "label")
      cell.prepareForReuse()
      configure(cell, label, typography: typography, actions: actions)
      let labelFrame = try #require(label.layout.languageLineFrame)
      #expect(view.iconViewForTesting.isHidden)
      #expect(view.accessibilityTraits.contains(.staticText))
      #expect(!view.accessibilityActivate())
      #expect(cell.contentView.hitTest(CGPoint(x: labelFrame.minX + 5, y: labelFrame.midY), with: nil) !== view)

      let plain = try Self.content(text: "hello", line: nil, postKey: "plain")
      cell.prepareForReuse()
      configure(cell, plain, typography: typography, actions: actions)
      #expect(view.isHidden && asked.count == 1)
    }

    @Test("Translate from takes taps over a full touch target, and leaves links in the text alone")
    func translateHasFullTouchTarget() throws {
      let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
      let line = Self.line("Translate from French", translates: true, typography: typography)
      let cell = NativeFeedPostCell(frame: .zero)

      let plain = try Self.content(text: Self.french, line: line, postKey: "target")
      configure(cell, plain, typography: typography, actions: NativeFeedRowTestFactory.noOpActions)
      let view = try #require(cell.languageLineViewForTesting)
      let target = view.convert(view.effectiveHitTargetBounds, to: cell.contentView)
      #expect(min(target.width, target.height) >= ControlHeight.minHitTarget)
      // The target covers the end of the text, which is the part another view could take.
      #expect(target.minY < plain.layout.textFrame.maxY)
      for touchX in [target.minX + 1, target.midX, target.maxX - 1] {
        for touchY in stride(from: target.minY + 0.5, to: target.maxY, by: 1) {
          let point = CGPoint(x: touchX, y: touchY)
          #expect(cell.contentView.hitTest(point, with: nil) === view, "at \(point)")
        }
      }

      let linked = try Self.content(text: Self.french, line: line, postKey: "linked", linked: true)
      cell.prepareForReuse()
      configure(cell, linked, typography: typography, actions: NativeFeedRowTestFactory.noOpActions)
      let overLink = CGPoint(x: target.minX + 5, y: linked.layout.textFrame.maxY - 3)
      #expect(target.contains(overLink))
      #expect(cell.contentView.hitTest(overLink, with: nil) !== view)
      let frame = try #require(linked.layout.languageLineFrame)
      #expect(cell.contentView.hitTest(CGPoint(x: frame.minX + 5, y: frame.midY), with: nil) === view)
    }

    private func configure(
      _ cell: NativeFeedPostCell, _ content: NativeFeedRowContent, typography: FeedRowTypography,
      actions: NativeFeedRowActions
    ) {
      cell.configure(content, typography: typography, actions: actions, shadowUpdates: nil)
      cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
      cell.layoutIfNeeded()
    }
  }
#endif
