//
//  PostStatsView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/26/25.
//

import SwiftUI
import NukeUI
import Petrel

struct PostStatsView: View {
    let post: AppBskyFeedDefs.PostView
    @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private static let baseUnit: CGFloat = 3
    
    // Only display if any stat is available
    private var hasAnyStats: Bool {
        (post.replyCount != nil && post.replyCount! > 0) ||
        (post.repostCount != nil && post.repostCount! > 0) ||
        (post.likeCount != nil && post.likeCount! > 0) ||
        (post.quoteCount != nil && post.quoteCount! > 0)
    }

    private var hasKnownLikers: Bool {
        if let knownLikers = post.viewer?.knownLikers, !knownLikers.actors.isEmpty {
            return true
        }
        return false
    }
    
    var body: some View {
        if hasAnyStats || hasKnownLikers {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                    .padding(.horizontal, Self.baseUnit * 2)
                // Known likers preview row
                if let knownLikers = post.viewer?.knownLikers, !knownLikers.actors.isEmpty {
                    knownLikersView(knownLikers)
                }

                if hasAnyStats {
                
                FlowLayout(
                    horizontalSpacing: Self.baseUnit * 4,
                    verticalSpacing: Self.baseUnit * 4
                ) {
                    // Replies stat
                    if let replyCount = post.replyCount, replyCount > 0 {
                        Text(styledStatText(
                            String(
                                localized: "\(replyCount) replies",
                                locale: locale,
                                comment: "Reply count label in post stats — variable is the number of replies."
                            ),
                            count: replyCount
                        ))
                    }

                    // Reposts stat with tap gesture
                    if let repostCount = post.repostCount, repostCount > 0 {
                        Text(styledStatText(
                            String(
                                localized: "\(repostCount) reposts",
                                locale: locale,
                                comment: "Repost count label in post stats — variable is the number of reposts."
                            ),
                            count: repostCount
                        ))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            path.append(NavigationDestination.postReposts(post.uri.uriString()))
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Shows who reposted")
                    }
                    
                    // Likes stat with tap gesture
                    if let likeCount = post.likeCount, likeCount > 0 {
                        Text(styledStatText(
                            String(
                                localized: "\(likeCount) likes",
                                locale: locale,
                                comment: "Like count label in post stats — variable is the number of likes."
                            ),
                            count: likeCount
                        ))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            path.append(NavigationDestination.postLikes(post.uri.uriString()))
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Shows who liked")
                    }
                    
                    // Quotes stat with tap gesture
                    if let quoteCount = post.quoteCount, quoteCount > 0 {
                        Text(styledStatText(
                            String(
                                localized: "\(quoteCount) quotes",
                                locale: locale,
                                comment: "Quote count label in post stats — variable is the number of quote posts."
                            ),
                            count: quoteCount
                        ))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            path.append(NavigationDestination.postQuotes(post.uri.uriString()))
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Shows quotes of this post")
                    }
                }
                    .padding(.top, Self.baseUnit * 2)
                    .padding(.horizontal, Self.baseUnit * 2)
                    .padding(.vertical, Self.baseUnit * 3)
                    .appFont(AppTextRole.body)
                }
                Divider()
                    .padding(.horizontal, Self.baseUnit * 2)
                    .padding(.vertical, Self.baseUnit * 2)
            }
        } else {
            // No stats available – render nothing
            EmptyView()
        }
    }
}

private extension PostStatsView {
    /// Styles the locale-formatted count as primary bold while keeping the surrounding label secondary,
    /// preserving any language's word order without duplicating digits or emitting bare `"%lld"` keys.
    func styledStatText(_ localizedText: String, count: Int) -> AttributedString {
        var attributed = AttributedString(localizedText)
        attributed.foregroundColor = .secondary
        let formattedCount = count.formatted(.number.locale(locale))
        if let range = attributed.range(of: formattedCount) {
            attributed[range].foregroundColor = .primary
            attributed[range].inlinePresentationIntent = .stronglyEmphasized
        } else if let fallbackRange = attributed.range(of: String(count)) {
            attributed[fallbackRange].foregroundColor = .primary
            attributed[fallbackRange].inlinePresentationIntent = .stronglyEmphasized
        }
        return attributed
    }

    @ViewBuilder
    func knownLikersView(_ knownLikers: AppBskyFeedDefs.KnownLikers) -> some View {
        let maxAvatars = 3
        let avatarSize: CGFloat = 20
        let actorsToShow = Array(knownLikers.actors.prefix(maxAvatars))

        HStack(spacing: 8) {
            // Overlapping avatars
            HStack(spacing: -6) {
                ForEach(Array(actorsToShow.enumerated()), id: \.element.did) { index, actor in
                    LazyImage(url: URL(string: actor.avatar?.uriString() ?? "")) { state in
                        if let image = state.image {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Circle().fill(Color.secondary.opacity(0.3))
                        }
                    }
                    .frame(width: avatarSize, height: avatarSize)
                    .clipShape(Circle())
                    .overlay(
                        Circle().stroke(
                            Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme),
                            lineWidth: 1.5
                        )
                    )
                    .zIndex(Double(maxAvatars - index))
                }
            }

            // Text: "Liked by [name] and X others"
            Text(knownLikersText(knownLikers))
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, Self.baseUnit * 2)
        .padding(.top, Self.baseUnit * 2)
        .padding(.bottom, hasAnyStats ? Self.baseUnit : Self.baseUnit * 2)
        .contentShape(Rectangle())
        .onTapGesture {
            path.append(NavigationDestination.postLikes(post.uri.uriString()))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(knownLikersText(knownLikers))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows who liked")
    }

    func knownLikersText(_ knownLikers: AppBskyFeedDefs.KnownLikers) -> String {
        let actors = knownLikers.actors
        guard let first = actors.first else { return "" }
        let firstName = first.displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? first.displayName!
            : "@\(first.handle)"

        let remaining = knownLikers.count - 1
        if remaining <= 0 || actors.count == 1 {
            return String(
                localized: "Liked by \(firstName)",
                locale: locale,
                comment: "Attribution when one followed user liked a post — variable is their display name or handle."
            )
        } else if actors.count == 2 && remaining == 1 {
            let second = actors[1]
            let secondName = second.displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? second.displayName!
                : "@\(second.handle)"
            return String(
                localized: "Liked by \(firstName) and \(secondName)",
                locale: locale,
                comment: "Attribution when two followed users liked a post — first and second variables are their display names or handles."
            )
        } else {
            return String(
                localized: "Liked by \(firstName) and \(remaining) others",
                locale: locale,
                comment: "Attribution when multiple users liked a post — first variable is a followed user's name, second is the remaining count."
            )
        }
    }
}
/// A layout that arranges views in a horizontal flow, wrapping to the next line when needed.
struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat
    var alignment: FlowAlignment = .leading

    enum FlowAlignment {
        case leading, center, trailing
    }

     struct Cache {
        var sizes: [CGSize] = []
        var maxItemWidth: CGFloat = 0
        fileprivate var metrics: FlowLayoutMetrics?
        var lastResolvedWidth: CGFloat?
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        let measuredSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        if cache.sizes != measuredSizes {
            cache.sizes = measuredSizes
            cache.maxItemWidth = measuredSizes.map { $0.width }.max() ?? 0
            cache.metrics = nil
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        updateCache(&cache, subviews: subviews)

        guard !cache.sizes.isEmpty else { return .zero }

        let resolvedWidth = resolveWidth(from: proposal, cache: &cache)
        let metrics = metrics(forWidth: resolvedWidth, cache: &cache)
        return metrics.size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        updateCache(&cache, subviews: subviews)

        guard !cache.sizes.isEmpty else { return }

        let targetWidth = max(bounds.width, cache.maxItemWidth)
        let metrics = metrics(forWidth: targetWidth, cache: &cache)

        var y = bounds.minY

        for (lineIndex, line) in metrics.lines.enumerated() {
            var x = bounds.minX + horizontalOffset(for: line.width, in: bounds.width)

            for index in line.range {
                let subview = subviews[index]
                let size = cache.sizes[index]
                let proposal = ProposedViewSize(width: size.width, height: size.height)

                subview.place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: proposal
                )

                x += size.width + horizontalSpacing
            }

            y += line.height
            if lineIndex != metrics.lines.indices.last {
                y += verticalSpacing
            }
        }
    }

    private func resolveWidth(from proposal: ProposedViewSize, cache: inout Cache) -> CGFloat {
        if let width = proposal.width, width.isFinite {
            let minimum = max(cache.maxItemWidth, 0)
            cache.lastResolvedWidth = max(width, minimum)
            return cache.lastResolvedWidth ?? width
        }

        if let cachedWidth = cache.lastResolvedWidth, cachedWidth.isFinite {
            return max(cachedWidth, cache.maxItemWidth)
        }

        let fallback = max(cache.maxItemWidth, 0)
        cache.lastResolvedWidth = fallback
        return fallback
    }

    private func metrics(forWidth width: CGFloat, cache: inout Cache) -> FlowLayoutMetrics {
        if let metrics = cache.metrics, metrics.width == width {
            return metrics
        }

        let adjustedWidth = max(width, cache.maxItemWidth)
        let metrics = FlowLayoutMetrics.calculate(
            sizes: cache.sizes,
            availableWidth: adjustedWidth,
            horizontalSpacing: horizontalSpacing,
            verticalSpacing: verticalSpacing
        )

        cache.metrics = metrics
        cache.lastResolvedWidth = adjustedWidth
        return metrics
    }

    private func horizontalOffset(for lineWidth: CGFloat, in containerWidth: CGFloat) -> CGFloat {
        switch alignment {
        case .leading:
            return 0
        case .center:
            return max((containerWidth - lineWidth) / 2, 0)
        case .trailing:
            return max(containerWidth - lineWidth, 0)
        }
    }
}

struct FlowLayoutMetrics {
    struct Line {
        let range: Range<Int>
        let width: CGFloat
        let height: CGFloat
    }

    let width: CGFloat
    let lines: [Line]
    let size: CGSize

    static func calculate(
        sizes: [CGSize],
        availableWidth: CGFloat,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat
    ) -> FlowLayoutMetrics {
        let adjustedWidth = max(availableWidth, sizes.map(\.width).max() ?? 0)

        var lines: [Line] = []
        var lineStart = sizes.startIndex
        var currentLineWidth: CGFloat = 0
        var currentLineHeight: CGFloat = 0

        func appendLine(endingAt endIndex: Int) {
            guard endIndex > lineStart else { return }
            let line = Line(
                range: lineStart..<endIndex,
                width: currentLineWidth,
                height: currentLineHeight
            )
            lines.append(line)
            lineStart = endIndex
            currentLineWidth = 0
            currentLineHeight = 0
        }

        for (index, size) in sizes.enumerated() {
            let exceedsLine = currentLineWidth > 0 && currentLineWidth + horizontalSpacing + size.width > adjustedWidth
            if exceedsLine {
                appendLine(endingAt: index)
            }

            let spacing = currentLineWidth == 0 ? 0 : horizontalSpacing
            currentLineWidth += spacing + size.width
            currentLineHeight = max(currentLineHeight, size.height)
        }

        appendLine(endingAt: sizes.endIndex)

        let totalHeight = lines.reduce(0) { $0 + $1.height } + verticalSpacing * CGFloat(max(lines.count - 1, 0))

        return FlowLayoutMetrics(
            width: adjustedWidth,
            lines: lines,
            size: CGSize(width: adjustedWidth, height: totalHeight)
        )
    }
}

#if DEBUG
#Preview("PostStatsView") {
  AsyncPreviewDataContent { appState in
    await PreviewData.firstPostView(from: appState)
  } content: { _, postView in
    PostStatsView(post: postView, path: .constant(CatbirdNavigationPath()))
      .padding()
  }
}
#endif
