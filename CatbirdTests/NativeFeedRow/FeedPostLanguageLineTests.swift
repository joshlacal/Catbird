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

  private static func line(
    _ text: String, translates: Bool, typography: FeedRowTypography
  ) -> NativeFeedRowLanguageLineContent {
    NativeFeedRowLanguageLineContent(
      attributedText: NSAttributedString(
        string: text,
        attributes: [
          .font: translates ? typography.translateLabel : typography.languageLabel,
          .kern: typography.kerning,
          .foregroundColor: UIColor.label,
          .paragraphStyle: translates
            ? typography.translateLabelParagraphStyle : typography.languageLabelParagraphStyle,
        ]),
      offersTranslation: translates)
  }

  /// A row for `text`, with `line` under it.
  private static func content(
    text: String, line: NativeFeedRowLanguageLineContent?, postKey: String
  ) throws -> NativeFeedRowContent {
    let base = try NativeFeedRowTestFactory.content(text: text, postKey: postKey)
    let input = FeedRowLayoutInput(
      postID: postKey, width: width, typography: NativeFeedRowTestFactory.typography(contentSize: .large),
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, languageLine: line?.layoutInput)
    return NativeFeedRowContent(
      post: base.post, postID: postKey, layout: FeedRowLayoutEngine.layout(input), text: base.text,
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

  /// `Post` pads its text and the line; the native frames leave that padding out.
  @Test("The text and the line are as tall as SwiftUI's Post draws them", arguments: [
    (french, "fr"), ("ok", "fr"), (french + "\n" + french, "fr"),
  ])
  func heightMatchesHostedPost(text: String, language: String) async throws {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://language-line.invalid")))
    let appState = AppState(userDID: "did:plc:languageline", client: client, regulatoryChecker: NoAgePrompt())
    defer { appState.cleanup() }
    appState.appSettings.showLanguageIndicators = true
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { sceneContext.invalidate() }
    let coordinator = NativeFeedRowCoordinator(
      navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext)
    let cached = try FeedRowTestPosts.cachedPost(text: text, langs: [language], postKey: "parity")
    let scale = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 3
    let byID = [cached.id: cached]
    coordinator.beginSnapshot(
      posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init),
      traits: UITraitCollection { traits in traits.displayScale = scale })
    coordinator.didApplySnapshot()
    let row = try #require(coordinator.nativeRow(forPostID: cached.id))
    let layout = try #require(coordinator.content(for: row, width: Self.width)).layout
    let line = try #require(layout.languageLineFrame)

    let post = try #require(try cached.feedViewPost.post.record.decoded(AppBskyFeedPost.self))
    let inset = FeedRowMetrics.textHorizontal
    let host = UIHostingController(
      rootView: Post(post: post, isSelectable: false, path: .constant(CatbirdNavigationPath()))
        .environment(appState)
        .environment(\.fontManager, appState.fontManager)
        .fixedSize(horizontal: false, vertical: true))
    let hosted = host.sizeThatFits(
      in: CGSize(width: layout.textFrame.width + inset * 2, height: .greatestFiniteMagnitude)
    ).height
    let native = inset + line.maxY - layout.textFrame.minY
    #expect(abs(hosted - native) < 0.5, "native \(native) hosted \(hosted)")
  }

  @Test("Tapping Translate from asks for that row; the plain name takes no touches")
  func tapAsksForTranslation() throws {
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    var asked: [(postID: String, isParent: Bool)] = []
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
    #expect(view.effectiveHitTargetBounds.height >= ControlHeight.minHitTarget)
    #expect(view.accessibilityActivate())
    #expect(asked.map(\.postID) == ["tap"])
    #expect(asked.first?.isParent == false)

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
    #expect(view.isHidden)
    #expect(asked.count == 1)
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
