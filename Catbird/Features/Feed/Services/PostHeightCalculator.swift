#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import Petrel
import CoreGraphics
import SwiftUI

#if os(iOS)
/// Calculates consistent post heights before rendering to improve scroll stability
@MainActor
class PostHeightCalculator {
    // Configuration for the calculator with default values
    struct Config {
        // Main layout settings
        let maxWidth: CGFloat
        let textFont: UIFont
        let lineSpacing: CGFloat
        let letterSpacing: CGFloat
        let verticalPadding: CGFloat
        let contentSpacing: CGFloat
        
        // Image dimensions
        let imageGridAspectRatio: CGFloat
        let maxSingleImageHeight: CGFloat
        
        // External embed dimensions
        let externalEmbedHeight: CGFloat
        let externalEmbedThumbHeight: CGFloat
        
        // Record embed dimensions
        let recordEmbedHeight: CGFloat
        let recordWithMediaSpacing: CGFloat
        
        // Avatar dimensions
        let avatarContainerWidth: CGFloat
        
        // Button heights
        let actionButtonsHeight: CGFloat
        
        // Video player dimensions
        let videoControlsHeight: CGFloat

        // Gallery carousel height (size-class dependent, captured at config creation)
        let galleryCarouselHeight: CGFloat

        @MainActor
        static func standard(containerWidth: CGFloat, traitCollection: UITraitCollection) -> Config {
            Config(
                maxWidth: max(1, min(600, containerWidth) - 9),
                textFont: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection),
                lineSpacing: 1.2,
                letterSpacing: 0.2,
                verticalPadding: 12,
                contentSpacing: 8,
            
                imageGridAspectRatio: 1.667,
                maxSingleImageHeight: 800,
            
                externalEmbedHeight: 120,
                externalEmbedThumbHeight: 80,
            
                recordEmbedHeight: 150,
                recordWithMediaSpacing: 8,
            
                avatarContainerWidth: 54,
            
                actionButtonsHeight: 36,

                videoControlsHeight: 40,

                galleryCarouselHeight: traitCollection.horizontalSizeClass == .regular
                    ? GalleryEmbedView.regularCarouselHeight
                    : GalleryEmbedView.compactCarouselHeight
            )
        }
    }

    private var config: Config
    
    // Enhanced height cache with better memory management
    private var heightCache = NSCache<NSString, NSNumber>()
    
    // Cache for text size calculations to avoid repeated expensive operations
    private var textSizeCache = NSCache<NSString, NSValue>()
    private var textAttributes: [NSAttributedString.Key: Any] = [:]
    
    init(config: Config) {
        self.config = config
        rebuildTextAttributes()
        setupCacheConfiguration()
    }

    private func rebuildTextAttributes() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = config.lineSpacing
        textAttributes = [
            .font: config.textFont,
            .paragraphStyle: paragraphStyle.copy() as? NSParagraphStyle ?? paragraphStyle,
            .kern: config.letterSpacing
        ]
    }

    /// Configure cache settings for optimal memory usage
    private func setupCacheConfiguration() {
        // Configure height cache
        heightCache.countLimit = 1000 // Limit to 1000 entries
        heightCache.totalCostLimit = 1024 * 1024 // 1MB limit
        
        // Configure text size cache
        textSizeCache.countLimit = 500 // Limit to 500 text calculations
        textSizeCache.totalCostLimit = 512 * 1024 // 512KB limit
    }
    
    // MARK: - Public API
    
    /// Calculates height for a post, with caching for performance
    func calculateHeight(for post: AppBskyFeedDefs.PostView, mode: CalculationMode = .compact) -> CGFloat {
        // Use post URI and mode as cache key (avoiding CID multibase base32 stringification)
        let cacheKey = "\(post.uri.uriString())-\(mode.rawValue)" as NSString
        
        if let cachedHeight = heightCache.object(forKey: cacheKey) {
            return cachedHeight.doubleValue
        }
        
        let height = calculateUncachedHeight(for: post, mode: mode)
        heightCache.setObject(NSNumber(value: Double(height)), forKey: cacheKey)
        
        
        return height
    }
    
    /// Calculate height for a parent post (may have special rendering)
    func calculateParentPostHeight(for parentPost: ParentPost) -> CGFloat {
        switch parentPost.threadItem.value {
        case .appBskyUnspeccedDefsThreadItemPost(let threadItemPost):
            return calculateHeight(for: threadItemPost.post, mode: .parentInThread)
            
        case .appBskyUnspeccedDefsThreadItemNotFound, .appBskyUnspeccedDefsThreadItemBlocked,
             .appBskyUnspeccedDefsThreadItemNoUnauthenticated, .unexpected:
            return 60 // Standard height for error states
        }
    }
    
    /// Refresh estimates when the collection view's available space or text traits change.
    @MainActor
    @discardableResult
    func updateLayout(containerWidth: CGFloat, traitCollection: UITraitCollection) -> Bool {
        guard containerWidth.isFinite, containerWidth > 0 else { return false }
        let updated = Config.standard(containerWidth: containerWidth, traitCollection: traitCollection)
        guard updated.maxWidth != config.maxWidth
            || updated.textFont != config.textFont
            || updated.galleryCarouselHeight != config.galleryCarouselHeight else { return false }
        config = updated
        rebuildTextAttributes()
        invalidateCache()
        return true
    }

    /// Invalidate all caches
    func invalidateCache() {
        heightCache.removeAllObjects()
        textSizeCache.removeAllObjects()
    }
    
    // MARK: - Calculation Modes
    
    enum CalculationMode: String {
        case compact // For feed views
        case expanded // For detailed views
        case parentInThread // For parent posts in thread view
        case mainPost // For main post in thread view
    }
    
    // MARK: - Thread Context
    
    // periphery:ignore - FeedSliceSerializationTests checks that standard rows skip slice decoding.
    /// Context information for thread-aware height calculation
    struct ThreadContext {
        let displayMode: ThreadDisplayMode
        let sliceItems: [ThreadSliceItem]?
        let hiddenCount: Int
        
        enum ThreadDisplayMode: String {
            case standard
            case expanded
            case collapsed
        }
        
        struct ThreadSliceItem {
            let post: AppBskyFeedDefs.PostView
            let parentAuthor: AppBskyActorDefs.ProfileViewBasic?
        }
        
        init(
            displayMode: ThreadDisplayMode = .standard,
            sliceItems: [ThreadSliceItem]? = nil,
            hiddenCount: Int = 0
        ) {
            self.displayMode = displayMode
            self.sliceItems = sliceItems
            self.hiddenCount = hiddenCount
        }
    }
    
    // MARK: - Private Height Calculation Logic
    
    private func calculateUncachedHeight(for post: AppBskyFeedDefs.PostView, mode: CalculationMode) -> CGFloat {
        var totalHeight: CGFloat = 0
        
        // Add top padding
        totalHeight += config.verticalPadding
        
        // Calculate header height (username, handle, time)
        totalHeight += 32 // Header with avatar, name, handle, timestamp
        
        // Get the post record
        guard let feedPost = post.record.decoded(AppBskyFeedPost.self) else {
            return totalHeight + config.verticalPadding // Return minimal height if post can't be processed
        }
        
        // Calculate text height
        let textHeight = calculateTextHeight(for: feedPost)
        totalHeight += textHeight
        
        // Add embed height if present
        if let embed = post.embed {
            if textHeight > 0 {
                totalHeight += config.contentSpacing // Add spacing between text and embed
            }
            totalHeight += calculateEmbedHeight(for: embed, labels: post.labels)
        }
        
        // Add action buttons height
        totalHeight += config.actionButtonsHeight
        
        // Add bottom padding
        totalHeight += config.verticalPadding
        
        // Apply mode-specific adjustments
        switch mode {
        case .expanded:
            // More spacing and details in expanded view
            totalHeight += 20
        case .parentInThread:
            // Parent posts may have extra indicators
            totalHeight += 8
        case .mainPost:
            // Main post may have extra styling
            totalHeight += 24
        default:
            break
        }
        
        return totalHeight
    }
    
    private func calculateTextHeight(for post: AppBskyFeedPost) -> CGFloat {
        if post.text.isEmpty {
            return 0
        }
        
        // Create cache key for text size calculation
        let textWidth = config.maxWidth - config.avatarContainerWidth
        let cacheKey = "\(post.text.hashValue)-\(textWidth)-\(config.textFont.pointSize)" as NSString
        
        // Check cache first
        if let cachedSize = textSizeCache.object(forKey: cacheKey) {
        return cachedSize.cgSizeValue.height
        }
        
        // Calculate text size if not cached using prebuilt attributes
        let textRect = post.text.boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: textAttributes,
            context: nil
        )
        
        // Add some padding for facets and text rendering
        let height = ceil(textRect.height) + 8
        
        // Cache the calculated size
        let size = CGSize(width: textWidth, height: height)
        textSizeCache.setObject(NSValue(cgSize: size), forKey: cacheKey)

        return height
    }
    
    private func calculateEmbedHeight(for embed: AppBskyFeedDefs.PostViewEmbedUnion, labels: [ComAtprotoLabelDefs.Label]?) -> CGFloat {
        switch embed {
        case .appBskyEmbedImagesView(let imagesView):
            return calculateImageEmbedHeight(for: imagesView)

        case .appBskyEmbedGalleryView(let galleryView):
            return calculateGalleryEmbedHeight(for: galleryView)

        case .appBskyEmbedExternalView(let externalView):
            return calculateExternalEmbedHeight(for: externalView)
            
        case .appBskyEmbedRecordView(let recordView):
            return calculateRecordEmbedHeight(for: recordView)
            
        case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
            return calculateRecordWithMediaEmbedHeight(for: recordWithMediaView, labels: labels)
            
        case .appBskyEmbedVideoView(let videoView):
            return calculateVideoEmbedHeight(for: videoView)
            
        case .unexpected:
            return 60 // Default height for unexpected embeds
        }
    }
    
    private func calculateImageEmbedHeight(for imagesView: AppBskyEmbedImages.View) -> CGFloat {
        let images = imagesView.images
        
        if images.isEmpty {
            return 0
        }
        
        // Calculate height based on number of images
        switch images.count {
        case 1:
            // Single image - use aspect ratio with max height
            let aspectRatio = images[0].aspectRatio.map { CGFloat($0.width) / CGFloat($0.height) } ?? 16/9
            let height = config.maxWidth / aspectRatio
            return min(height, config.maxSingleImageHeight)
            
        case 2:
            // Two images - side by side grid
            return config.maxWidth / 2 // Simple approximation
            
        case 3, 4:
            // Multi-image grid - use fixed aspect ratio
            return config.maxWidth / config.imageGridAspectRatio
            
        default:
            // For more than 4 images (though your UI seems to handle max 4)
            return config.maxWidth / config.imageGridAspectRatio
        }
    }
    
    private func calculateGalleryEmbedHeight(for galleryView: AppBskyEmbedGallery.View) -> CGFloat {
        let galleryImages = galleryView.items.compactMap { item -> AppBskyEmbedGallery.ViewImage? in
            if case .appBskyEmbedGalleryViewImage(let image) = item { return image } else { return nil }
        }

        if galleryImages.isEmpty {
            return 0
        }

        // 1-4 items render via the standard image grid; reuse its height logic
        if galleryImages.count <= 4 {
            let mappedImages = galleryImages.map {
                AppBskyEmbedImages.ViewImage(
                    thumb: $0.thumbnail,
                    fullsize: $0.fullsize,
                    alt: $0.alt,
                    aspectRatio: $0.aspectRatio
                )
            }
            return calculateImageEmbedHeight(for: AppBskyEmbedImages.View(images: mappedImages))
        }

        // 5+ items render as a fixed-height horizontal carousel; match the
        // size-class-dependent height GalleryEmbedView actually renders
        return config.galleryCarouselHeight + 8
    }

    private func calculateExternalEmbedHeight(for externalView: AppBskyEmbedExternal.View) -> CGFloat {
        if let card = StandardSiteCard(externalView.external) {
            return calculateStandardSiteHeight(for: card)
        }
        if let tileRef = TileReference.detect(external: externalView.external) {
            return calculateTileCardHeight(
                hasBanner: tileRef.previewThumbnailURL != nil,
                hasDescription: !(tileRef.previewDescription?.isEmpty ?? true)
            )
        }
        // Base height for the card
        var height = config.externalEmbedHeight
        
        // Check if this is a media.tenor.com GIF link that ExternalEmbedView converts to video.
        if let url = externalView.external.uri.url ?? URL(string: externalView.external.uri.uriString()),
           url.host?.lowercased() == "media.tenor.com" {
            // Prefer Tenor-provided dimensions when available (matches ExternalEmbedView).
            let aspectRatio: CGFloat = {
                if let widthStr = url.queryParameters?["ww"],
                   let heightStr = url.queryParameters?["hh"],
                   let width = Double(widthStr),
                   let height = Double(heightStr),
                   width > 0, height > 0 {
                    let ratio = CGFloat(width / height)
                    if ratio.isFinite, ratio > 0 {
                        return ratio
                    }
                }
                
                return 1.0 // Match ExternalEmbedView fallback when URL dimensions are unavailable
            }()
            
            // Calculate height based on width and aspect ratio
            // Tenor GIF rendering does not include extra controls area.
            return config.maxWidth / aspectRatio
        }
        
        // Add extra height if there is a thumbnail
        if externalView.external.thumb != nil {
            height += config.externalEmbedThumbHeight
        }
        
        return height
    }

    private func calculateStandardSiteHeight(for card: StandardSiteCard) -> CGFloat {
        let scale = config.textFont.pointSize / 17
        let width = max(1, config.maxWidth - 24)
        func textHeight(_ text: String, size: CGFloat, weight: UIFont.Weight = .medium,
            lines: Int? = nil, availableWidth: CGFloat) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let font = UIFont.systemFont(ofSize: size * scale, weight: weight)
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: max(1, availableWidth), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font], context: nil
            )
            guard let lines else { return ceil(bounds.height) }
            return min(ceil(bounds.height), ceil(font.lineHeight * CGFloat(lines)))
        }
        let metadataRows = [card.authorHandle, card.displayDomain].compactMap { $0 }.count
        let metadataHeight = CGFloat(metadataRows) * (16 * scale + 2)
        var height: CGFloat = 0
        if !card.isPublicationOnly {
            if card.thumbnailURL != nil { height += config.maxWidth / 1.91 + 8 }
            height += 24
            height += textHeight(card.external.title, size: 17, weight: .semibold, lines: 3, availableWidth: width)
            height += textHeight(card.external.description, size: 15,
                lines: card.thumbnailURL == nil ? 4 : 2, availableWidth: width) + 6
            if card.external.createdAt != nil || card.readingMinutes != nil { height += 16 * scale + 6 }
        }
        if card.publicationURL != nil {
            var identityHeight = textHeight(card.publicationTitle, size: 17, weight: .semibold,
                lines: 2, availableWidth: width - 54)
            if card.isPublicationOnly {
                identityHeight += textHeight(card.external.description, size: 15, lines: 4, availableWidth: width - 54) + 4
            }
            identityHeight += metadataHeight + 4
            let buttonTitle = card.publisher.map { String(localized: "Subscribe on \($0)") }
                ?? String(localized: "View publication")
            let buttonHeight = textHeight(buttonTitle, size: 15, weight: .semibold, availableWidth: width - 20)
            height += max(44, identityHeight) + 24 + 12 + max(44, buttonHeight)
            if !card.isPublicationOnly { height += 1 }
        } else {
            height += metadataHeight + 12
        }
        return height
    }
    
    private func calculateTileCardHeight(hasBanner: Bool, hasDescription: Bool) -> CGFloat {
        TileCardMetrics.estimatedIdleHeight(hasBanner: hasBanner, hasDescription: hasDescription)
    }

    private func calculateRecordEmbedHeight(for recordView: AppBskyEmbedRecord.View) -> CGFloat {
        if RecordEmbedView.tileReference(for: recordView.record) != nil {
            return calculateTileCardHeight(hasBanner: false, hasDescription: true)
        }
        // Handle different record types
        switch recordView.record {
        case .appBskyEmbedRecordViewRecord:
            return config.recordEmbedHeight
            
        case .appBskyEmbedRecordViewNotFound:
            return 60 // Shorter height for error states

        case .appBskyEmbedRecordViewBlocked, 
             .appBskyEmbedRecordViewDetached:
            return 60 // Shorter height for error states
            
        case .appBskyFeedDefsGeneratorView,
             .appBskyGraphDefsListView,
             .appBskyLabelerDefsLabelerView,
             .appBskyGraphDefsStarterPackViewBasic:
            return 100 // Medium height for special record types
            
        case .unexpected:
            return 60
        }
    }
    
    // periphery:ignore:parameters labels
    private func calculateRecordWithMediaEmbedHeight(for recordWithMediaView: AppBskyEmbedRecordWithMedia.View, labels: [ComAtprotoLabelDefs.Label]?) -> CGFloat {
        // Calculate record embed height
        let recordHeight = calculateRecordEmbedHeight(for: recordWithMediaView.record)
        
        // Calculate media height based on media type
        var mediaHeight: CGFloat = 0
        switch recordWithMediaView.media {
        case .appBskyEmbedImagesView(let imagesView):
            mediaHeight = calculateImageEmbedHeight(for: imagesView)

        case .appBskyEmbedGalleryView(let galleryView):
            mediaHeight = calculateGalleryEmbedHeight(for: galleryView)

        case .appBskyEmbedExternalView(let externalView):
            mediaHeight = calculateExternalEmbedHeight(for: externalView)
            
        case .appBskyEmbedVideoView(let videoView):
            mediaHeight = calculateVideoEmbedHeight(for: videoView)
            
        case .unexpected:
            mediaHeight = 0
        }
        
        // Return combined height with spacing
        return mediaHeight + config.recordWithMediaSpacing + recordHeight
    }
    
    private func calculateVideoEmbedHeight(for videoView: AppBskyEmbedVideo.View) -> CGFloat {
        // Calculate aspect ratio
        let aspectRatio = videoView.aspectRatio.map { CGFloat($0.width) / CGFloat($0.height) } ?? 16/9
        
        // Calculate height based on width and aspect ratio
        let height = config.maxWidth / aspectRatio
        
        // Add height for video controls
        return height + config.videoControlsHeight
    }
}

// MARK: - ThreadContext Extensions

extension PostHeightCalculator.ThreadContext {
    // periphery:ignore - FeedSliceSerializationTests checks that standard rows skip slice decoding.
    /// Create ThreadContext from CachedFeedViewPost for seamless integration
    init(from cachedPost: CachedFeedViewPost) {
        // Determine display mode from cached post
        let displayMode: ThreadDisplayMode
        switch cachedPost.threadDisplayMode {
        case "expanded":
            displayMode = .expanded
        case "collapsed":
            displayMode = .collapsed
        default:
            displayMode = .standard
        }
        
        // Convert slice items only for multi-post thread display modes so standard rows
        // never decode legacy serializedSliceItems payloads during height estimation.
        var sliceItems: [ThreadSliceItem]? = nil
        if displayMode != .standard, let cachedSliceItems = cachedPost.sliceItems {
            sliceItems = cachedSliceItems.map { cachedSliceItem in
                ThreadSliceItem(
                    post: cachedSliceItem.post,
                    parentAuthor: cachedSliceItem.parentAuthor
                )
            }
        }
        
        self.init(
            displayMode: displayMode,
            sliceItems: sliceItems,
            hiddenCount: cachedPost.threadHiddenCount ?? 0
        )
    }
}

#else

// macOS stubs - simplified height estimation
class PostHeightCalculator {
    static let shared = PostHeightCalculator()
    
    enum CalculationMode: String {
        case compact, expanded, parentInThread, mainPost
    }
    
    struct ThreadContext {
        enum ThreadDisplayMode: String {
            case standard, expanded, collapsed
        }
        
        struct ThreadSliceItem {
            let post: AppBskyFeedDefs.PostView
            let parentAuthor: AppBskyActorDefs.ProfileViewBasic?
        }
        
        let displayMode: ThreadDisplayMode
        let sliceItems: [ThreadSliceItem]?
        let hiddenCount: Int
        
        init(displayMode: ThreadDisplayMode = .standard, sliceItems: [ThreadSliceItem]? = nil, hiddenCount: Int = 0) {
            self.displayMode = displayMode
            self.sliceItems = sliceItems
            self.hiddenCount = hiddenCount
        }
        
        init(from cachedPost: CachedFeedViewPost) {
            self.displayMode = .standard
            self.sliceItems = nil
            self.hiddenCount = 0
        }
    }
    
    static func estimatedHeight(for post: AppBskyFeedDefs.PostView, mode: CalculationMode = .compact) -> CGFloat {
        return 200 // Simple fixed height for macOS
    }
    
    func calculateHeight(for post: AppBskyFeedDefs.PostView, mode: CalculationMode = .compact) -> CGFloat {
        return 200
    }
    
    func calculateParentPostHeight(for parentPost: ParentPost) -> CGFloat {
        return 180
    }
    
    func invalidateCache() {
        // No-op on macOS
    }
    
}

#endif
