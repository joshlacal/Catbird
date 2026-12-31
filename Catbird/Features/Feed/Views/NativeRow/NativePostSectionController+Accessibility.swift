#if os(iOS)
  import UIKit

  // MARK: - VoiceOver Order

  extension NativePostSectionController {
    /// The post's parts in the order VoiceOver reads them.
    func buildPostAccessibilityElements() -> [UIView] {
      let flags = currentPostFlags
      func leaves(_ slots: FeedRowLeafSlot...) -> [UIView?] {
        slots.filter(flags.leaves.contains).map { leafViews[$0] }
      }
      if flags.leaves.contains(.post) { return leaves(.post).compactMap { $0 } }
      var elements = leaves(.banner)
      elements.append(avatarView)
      if flags.leaves.contains(.card) { return (elements + leaves(.card)).compactMap { $0 } }
      elements += [headerView, flags.showsReadingTime ? readingTimeLabel : nil, optionsButton]
      elements += leaves(.topic)
      elements.append(flags.hasReplyIndicator ? replyIndicatorView : nil)
      elements += leaves(.gate, .labels)
      elements += [
        flags.showsText ? textView : nil,
        flags.hasLanguageLine ? languageLineView : nil,
        flags.hasImageGrid ? imageGridView : nil,
        flags.hasGalleryCarousel ? galleryCarouselView : nil,
        flags.hasExternalEmbed ? externalEmbedView : nil,
        flags.hasVideoEmbed ? videoEmbedView : nil
      ]
      elements += leaves(.embed)
      elements += [flags.hasQuoteCard ? quoteCardView : nil, actionBar, Self.shown(knownLikersControl)]
      return elements.compactMap { $0 }
    }

    private static func shown(_ view: UIView?) -> UIView? {
      view?.isHidden == false ? view : nil
    }
  }
#endif
