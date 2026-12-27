//
//  SearchLoadingSkeletonView.swift
//  Catbird
//
//  Loading skeleton view for search results
//

import SwiftUI

/// Skeleton loading view shown during search operations
struct SearchLoadingSkeletonView: View {
    @Environment(\.catbirdTheme) private var theme
    
    var body: some View {
        ScrollView {
            VStack(spacing: Space.lg) {
                // Profiles section skeleton
                SearchSectionSkeleton(
                    title: LocalizedStringResource("Profiles", comment: "Search loading skeleton section header for user profiles"),
                    icon: "person",
                    itemCount: 3,
                    itemType: .profile
                )
                
                // Posts section skeleton
                SearchSectionSkeleton(
                    title: LocalizedStringResource("Posts", comment: "Search loading skeleton section header for posts"),
                    icon: "text.bubble",
                    itemCount: 3,
                    itemType: .post
                )
                
                // Feeds section skeleton
                SearchSectionSkeleton(
                    title: LocalizedStringResource("Feeds", comment: "Search loading skeleton section header for custom feeds"),
                    icon: "rectangle.on.rectangle.angled", 
                    itemCount: 2,
                    itemType: .feed
                )
            }
            .mainContentFrame()
            .padding(.top, Space.sm)
        }
        .background(theme.surface(.grouped))
    }
}

/// Individual section skeleton for search results
struct SearchSectionSkeleton: View {
    let title: LocalizedStringResource
    let icon: String
    let itemCount: Int
    let itemType: SearchSkeletonItemType
    
    @Environment(\.catbirdTheme) private var theme
    
    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            // Section header
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(theme.text(.secondary))
                    .appFont(AppTextRole.subheadline)
                
                Text(title)
                    .appFont(AppTextRole.headline.weight(.semibold))
                
                Spacer()
            }
            .padding(.horizontal, Space.screenMargin)
            .padding(.top, Space.md)
            
            // Skeleton items
            VStack(spacing: Space.sm) {
                ForEach(0..<itemCount, id: \.self) { _ in
                    SkeletonItemView(type: itemType)
                }
            }
        }
        .background(theme.surface(.card))
        .catbirdClip(.md)
    }
}

/// Individual skeleton item based on type
struct SkeletonItemView: View {
    let type: SearchSkeletonItemType
    
    @Environment(\.catbirdTheme) private var theme
    
    var body: some View {
        HStack(spacing: Space.md) {
            // Avatar/Icon
            Circle()
                .fill(theme.surface(.elevated))
                .frame(width: avatarSize, height: avatarSize)
                .catbirdShimmer()
            
            // Content
            VStack(alignment: .leading, spacing: Space.sm) {
                // Title
                Radius.xs.shape
                    .fill(theme.surface(.elevated))
                    .frame(height: titleHeight)
                    .frame(maxWidth: titleWidth)
                    .catbirdShimmer()
                
                // Subtitle
                Radius.xs.shape
                    .fill(theme.border(.subtle))
                    .frame(height: subtitleHeight)
                    .frame(maxWidth: subtitleWidth)
                    .catbirdShimmer()
                
                // Additional content for posts
                if type == .post {
                    Radius.xs.shape
                        .fill(theme.border(.subtle))
                        .frame(height: Space.md)
                        .frame(maxWidth: .infinity)
                        .catbirdShimmer()
                }
            }
            
            Spacer()
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.md)
    }
    
    // Type-specific sizing
    private var avatarSize: CGFloat {
        switch type {
        case .profile: return 50
        case .post: return 40
        case .feed: return 50
        }
    }
    
    private var titleHeight: CGFloat { 16 }
    private var subtitleHeight: CGFloat { 12 }
    
    private var titleWidth: CGFloat {
        switch type {
        case .profile: return 140
        case .post: return 200
        case .feed: return 160
        }
    }
    
    private var subtitleWidth: CGFloat {
        switch type {
        case .profile: return 100
        case .post: return 120
        case .feed: return 90
        }
    }
}

/// Types of skeleton items to render
enum SearchSkeletonItemType {
    case profile
    case post
    case feed
}

// MARK: - Preview

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    SearchLoadingSkeletonView()
  }
}
#endif

