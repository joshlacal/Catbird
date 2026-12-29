//
//  ATProtoDeveloperMenuSupport.swift
//  Catbird
//
//  Shared SwiftUI and UIKit menu helpers for ATProto Developer Mode actions
//  and native stale-quote chip styling.
//

import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#endif

// MARK: - SwiftUI Developer Menu Section

/// Reusable menu section surfacing ATProto Developer Mode actions when enabled.
struct ATProtoDeveloperMenuSection: View {
  let uri: ATProtocolURI
  let liveCID: String?
  let authorDID: String?
  let onInspect: @MainActor (ATProtoInspectorTarget) -> Void

  @Environment(AppState.self) private var appState

  var body: some View {
    if appState.appSettings.atprotoDeveloperMode {
      Divider()

      Button {
        onInspect(.record(uri: uri, liveCID: liveCID))
      } label: {
        Label("Inspect ATProto Record", systemImage: "curlybraces")
      }

      Button {
        ATProtoDeveloperClipboard.copyATURI(
          uri.uriString(),
          toastManager: appState.toastManager
        )
      } label: {
        Label("Copy AT-URI", systemImage: "link")
      }

      Button {
        ATProtoDeveloperClipboard.copyAuthorDID(
          authorDID ?? uri.authority,
          toastManager: appState.toastManager
        )
      } label: {
        Label("Copy Author DID", systemImage: "person.text.rectangle")
      }
    }
  }
}

// MARK: - UIKit Developer Menu & Stale-Quote Helpers

#if os(iOS)
  struct StaleQuoteWarningColors {
    let tint: UIColor
    let fill: UIColor
    let border: UIColor
  }

  struct StaleQuoteButtonStyle {
    let typography: FeedRowTypography
    let colors: NativeFeedRowCardColors
  }

  @MainActor
  enum ATProtoDeveloperMenuActions {
    static func appendPostMenuSection(
      to sections: inout [[UIMenuElement]],
      post: AppBskyFeedDefs.PostView,
      context: PostOptionsMenuContext
    ) {
      let elements = postMenuElements(
        post: post,
        postState: context.postState,
        appState: context.appState
      )
      if !elements.isEmpty {
        sections.append(elements)
      }
    }

    static func postMenuElements(
      post: AppBskyFeedDefs.PostView,
      postState: PostState,
      appState: AppState
    ) -> [UIMenuElement] {
      guard appState.appSettings.atprotoDeveloperMode else { return [] }
      let postURI = post.uri
      let postURIString = post.uri.uriString()
      let liveCID = post.cid.string
      let authorDID = post.author.did.didString()
      return [
        UIAction.postOption(
          String(
            localized: "Inspect ATProto Record",
            comment: "Developer menu item to inspect raw ATProto record."
          ),
          systemImage: "curlybraces"
        ) {
          postState.recordInspectorTarget = .record(uri: postURI, liveCID: liveCID)
        },
        UIAction.postOption(
          String(
            localized: "Copy AT-URI",
            comment: "Developer menu item to copy the record's AT-URI."
          ),
          systemImage: "link"
        ) {
          ATProtoDeveloperClipboard.copyATURI(postURIString, toastManager: appState.toastManager)
        },
        UIAction.postOption(
          String(
            localized: "Copy Author DID",
            comment: "Developer menu item to copy the author's DID."
          ),
          systemImage: "person.text.rectangle"
        ) {
          ATProtoDeveloperClipboard.copyAuthorDID(authorDID, toastManager: appState.toastManager)
        }
      ]
    }

    static func handleFeedOverflowAction(
      _ actionID: FeedMenuActionID,
      sceneContext: SceneNavigationContext,
      appState: AppState
    ) {
      switch actionID {
      case .inspectRecord(let uriString, let liveCID):
        if let uri = try? ATProtocolURI(uriString: uriString) {
          sceneContext.presentRecordInspector(.record(uri: uri, liveCID: liveCID))
        }
      case .copyATURI(let uriString):
        ATProtoDeveloperClipboard.copyATURI(uriString, toastManager: appState.toastManager)
      case .copyAuthorDID(let did):
        ATProtoDeveloperClipboard.copyAuthorDID(did, toastManager: appState.toastManager)
      default:
        break
      }
    }

    static func warningColors(
      lightTheme: CatbirdThemeColors,
      darkTheme: CatbirdThemeColors,
      increaseContrast: Bool
    ) -> StaleQuoteWarningColors {
      let lightWarning = UIColor(lightTheme.semantic(.warning))
      let darkWarning = UIColor(darkTheme.semantic(.warning))
      let fillAlpha: CGFloat = increaseContrast ? 0.22 : 0.14
      let borderAlpha: CGFloat = increaseContrast ? 0.55 : 0.30
      return StaleQuoteWarningColors(
        tint: adaptiveColor(light: lightWarning, dark: darkWarning),
        fill: adaptiveColor(
          light: lightWarning.withAlphaComponent(fillAlpha),
          dark: darkWarning.withAlphaComponent(fillAlpha)
        ),
        border: adaptiveColor(
          light: lightWarning.withAlphaComponent(borderAlpha),
          dark: darkWarning.withAlphaComponent(borderAlpha)
        )
      )
    }

    static func applyStaleQuoteConfiguration(
      to button: UIButton,
      staleQuote: StaleQuoteState,
      showsCIDDiff: Bool,
      style: StaleQuoteButtonStyle
    ) {
      var config = UIButton.Configuration.plain()
      config.contentInsets = NSDirectionalEdgeInsets(
        top: Space.xs,
        leading: Space.sm,
        bottom: Space.xs,
        trailing: Space.sm
      )
      config.image = UIImage(
        systemName: "clock.arrow.circlepath",
        withConfiguration: UIImage.SymbolConfiguration(font: style.typography.quoteMetadata)
      )
      config.imagePadding = Space.xs
      config.baseForegroundColor = style.colors.warningTint
      config.titleAlignment = .leading
      config.attributedTitle = AttributedString(
        String(
          localized: "Edited since quoted",
          comment: "Status chip label on a stale quoted post."
        ),
        attributes: AttributeContainer([
          .font: style.typography.quoteName,
          .foregroundColor: style.colors.text
        ])
      )
      if showsCIDDiff {
        config.attributedSubtitle = makeStaleQuoteSubtitle(
          staleQuote: staleQuote,
          style: style
        )
      }
      config.background = makeStaleQuoteBackground(colors: style.colors)
      button.configuration = config
      button.contentHorizontalAlignment = .leading
      applyStaleQuoteAccessibility(
        to: button,
        staleQuote: staleQuote,
        showsCIDDiff: showsCIDDiff
      )
    }

    private static func makeStaleQuoteSubtitle(
      staleQuote: StaleQuoteState,
      style: StaleQuoteButtonStyle
    ) -> AttributedString {
      let metadataFont = style.typography.quoteMetadata
      let monoDescriptor =
        metadataFont.fontDescriptor.withDesign(.monospaced) ?? metadataFont.fontDescriptor
      let monoFont = UIFont(descriptor: monoDescriptor, size: metadataFont.pointSize)
      return AttributedString(
        staleQuote.compactCIDDiffSummary,
        attributes: AttributeContainer([
          .font: monoFont,
          .foregroundColor: style.colors.metadata
        ])
      )
    }

    private static func makeStaleQuoteBackground(
      colors: NativeFeedRowCardColors
    ) -> UIBackgroundConfiguration {
      var background = UIBackgroundConfiguration.clear()
      background.backgroundColor = colors.warningFill
      background.strokeColor = colors.warningBorder
      background.strokeWidth = colors.cardBorderWidth
      background.cornerRadius = Radius.md.value
      return background
    }

    private static func applyStaleQuoteAccessibility(
      to button: UIButton,
      staleQuote: StaleQuoteState,
      showsCIDDiff: Bool
    ) {
      button.accessibilityLabel =
        showsCIDDiff
        ? String(
          localized:
            "Edited since quoted, CID changed from \(staleQuote.pinnedCID) to \(staleQuote.liveCID)",
          comment: "VoiceOver label for stale-quote chip in developer mode."
        )
        : String(
          localized: "Edited since quoted",
          comment: "VoiceOver label for stale-quote chip."
        )
      button.accessibilityHint = String(
        localized: "Inspects the edit history or record CID mismatch",
        comment: "VoiceOver hint for stale-quote chip."
      )
    }

    private static func adaptiveColor(light: UIColor, dark: UIColor) -> UIColor {
      UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
  }

  extension NativeFeedRowCardColors {
    @MainActor
    func applyingWarningColors(
      light: CatbirdThemeColors,
      dark: CatbirdThemeColors,
      increaseContrast: Bool
    ) -> NativeFeedRowCardColors {
      let colors = ATProtoDeveloperMenuActions.warningColors(
        lightTheme: light,
        darkTheme: dark,
        increaseContrast: increaseContrast
      )
      return NativeFeedRowCardColors(
        text: text,
        metadata: metadata,
        cardSurface: cardSurface,
        cardBorder: cardBorder,
        cardBorderWidth: cardBorderWidth,
        mediaPlaceholder: mediaPlaceholder,
        mediaBadgeBackground: mediaBadgeBackground,
        mediaBadgeForeground: mediaBadgeForeground,
        mediaControlSurface: mediaControlSurface,
        mediaControlBorder: mediaControlBorder,
        usesOpaqueMediaControls: usesOpaqueMediaControls,
        videoCanvasBackground: videoCanvasBackground,
        accentChrome: accentChrome,
        elevatedSurface: elevatedSurface,
        prominentBorder: prominentBorder,
        warningTint: colors.tint,
        warningFill: colors.fill,
        warningBorder: colors.border
      )
    }
  }

  extension SearchViewController {
    func tryOpenATProtoInput(_ trimmed: String) -> Bool {
      ATProtoURIResolver.tryOpen(
        trimmed,
        appState: self.appState,
        sceneContext: self.sceneContext,
        tabIndex: 1
      )
    }
  }
#endif
