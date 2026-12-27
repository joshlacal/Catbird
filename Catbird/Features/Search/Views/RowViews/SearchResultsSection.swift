//
//  SearchResultsSection.swift
//  Catbird
//
//  Created on 3/9/25.
//  SRCH-011: Enhanced error states with better recovery options
//

import SwiftUI

/// A generic section wrapper for search results
struct ResultsSection<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: () -> Content
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        Section {
            content()
        } header: {
            Text(title)
                .appFont(AppTextRole.headline)
                .padding(.vertical, Space.sm)
                .padding(.horizontal, Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        }
    }
}

/// SRCH-011: Enhanced no results view with improved messaging and actions
struct NoResultsView: View {
    let query: String
    let type: String
    let icon: String
    let message: String?
    let actionLabel: String?
    let action: (() -> Void)?
    let isAnimationRepeating: Bool

    @Environment(\.catbirdTheme) private var theme
    @State private var isAnimating = false
    
    init(
        query: String,
        type: String = "results",
        icon: String = "magnifyingglass",
        message: String? = nil,
        actionLabel: String? = nil,
        action: (() -> Void)? = nil,
        isAnimationRepeating: Bool = true
    ) {
        self.query = query
        self.type = type
        self.icon = icon
        self.message = message
        self.actionLabel = actionLabel
        self.action = action
        self.isAnimationRepeating = isAnimationRepeating
    }
    
    var body: some View {
        VStack(spacing: Space.xl) {
            // SRCH-011: Enhanced icon with animation
            ZStack {
                Circle()
                    .fill(theme.surface(.elevated))
                    .frame(width: 96, height: 96)
                    .scaleEffect(isAnimating ? 1.1 : 1.0)
                    .opacity(isAnimating ? 0.5 : 0.8)
          .catbirdAnimation(
            .easeInOut(duration: 1.5).repeatForever(autoreverses: true),
            reducedFallback: nil,
            value: isAnimating
          )
                
                Image(systemName: icon)
                    .appFont(size: 48)
                    .foregroundStyle(theme.accentText)
          .catbirdSymbolPulse(options: isAnimationRepeating ? .repeating : .nonRepeating)
            }
            .padding(.bottom, Space.sm)
            
            VStack(spacing: Space.sm) {
                Text("No \(type) found")
                    .appFont(AppTextRole.title3.weight(.semibold))
                    .foregroundStyle(theme.text(.primary))
                
                // SRCH-011: Show query in a subtle way
                if !query.isEmpty {
                    Text("for \"\(query)\"")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                }
            }
            
            // SRCH-011: Enhanced help message with better formatting
            if let message = message {
                Text(message)
                    .appFont(AppTextRole.body)
                    .foregroundStyle(theme.text(.secondary))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.x3l)
                    .padding(.top, Space.xs)
            } else {
                // Default suggestions
                VStack(spacing: Space.md) {
                    suggestionRow(
                        icon: "checkmark.circle",
                        text: LocalizedStringResource("Try different keywords", comment: "Search empty state suggestion")
                    )
                    suggestionRow(
                        icon: "checkmark.circle",
                        text: LocalizedStringResource("Check your spelling", comment: "Search empty state suggestion")
                    )
                    suggestionRow(
                        icon: "checkmark.circle",
                        text: LocalizedStringResource("Use fewer or more general words", comment: "Search empty state suggestion")
                    )
                }
                .padding(.horizontal, Space.x3l)
            }
            
            // SRCH-011: Enhanced action button with glass effect
            if let actionLabel = actionLabel, let action = action {
                Button(action: action) {
                    HStack(spacing: Space.sm) {
                        Image(systemName: "arrow.counterclockwise")
                        Text(actionLabel)
                    }
                }
                .buttonStyle(.catbird(.primary, size: .lg))
                .padding(.top, Space.sm)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.x6l)
        .padding(.horizontal)
        .onAppear {
            isAnimating = true
        }
    }
    
    // SRCH-011: Helper view for suggestions
    private func suggestionRow(icon: String, text: LocalizedStringResource) -> some View {
        HStack(spacing: Space.sm) {
            Image(systemName: icon)
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.accentText)
            
            Text(text)
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.secondary))
            
            Spacer()
        }
        .padding(.vertical, Space.xs)
    }
}

/// SRCH-011: the failure screen for a search, with its own wording for server problems.
struct SearchErrorView: View {
  let error: Error
  let retryAction: () -> Void

  var body: some View {
    switch UserFacingError.kind(of: error) {
    case .notFound, .server:
      ErrorStateView(
        message: String(
          localized: "Search is temporarily unavailable. Try again later.",
          comment: "Error message shown when the search service returns a server error"
        ),
        title: title,
        style: .overlay,
        retryAction: retryAction
      )
    default:
      ErrorStateView(error: error, title: title, style: .overlay, retryAction: retryAction)
    }
  }

  private var title: String {
    String(localized: "Search Failed", comment: "Error state title when a search request fails.")
  }
}

#Preview("Results Section") {
    VStack(spacing: Space.lg) {
        ResultsSection(title: "Profiles") {
            Text("Profile results would go here")
                .padding()
        }
        
        EnhancedResultsSection(
            title: "Popular Feeds",
            icon: "rectangle.on.rectangle.angled",
            count: 5
        ) {
            Text("Feed results would go here")
                .padding()
        }
    }
    .padding(.vertical)
}

#Preview("No Results") {
    NoResultsView(
        query: "nonexistent123",
        type: "profiles",
        icon: "person.slash",
        message: "Try a different search term or check your spelling",
        actionLabel: "Clear Search",
        action: { }
    )
    .padding()
}
