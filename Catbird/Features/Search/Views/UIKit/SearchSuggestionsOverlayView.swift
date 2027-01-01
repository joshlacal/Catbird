#if os(iOS)
  import Petrel
  import SwiftUI

  // MARK: - SearchSuggestionsOverlayView

  struct SearchSuggestionsOverlayView: View {
    let viewModel: RefinedSearchViewModel
    let bridgeState: SearchUIKitBridgeState
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    let canUseAskCatbird: Bool
    let onBrowseCommunities: @MainActor () -> Void
    let onCommitSearch: @MainActor () -> Void
    let onOpenATProtoURI: @MainActor () -> Void
    let onAskCatbird: @MainActor (String) -> Void
    let onApplyRecentSearch: @MainActor (RecentSearchEntry) -> Void
    let onFillRecentSearch: @MainActor (RecentSearchEntry) -> Void
    let onSelectProfile: @MainActor (AppBskyActorDefs.ProfileViewBasic) -> Void
    let onSelectRecentProfile: @MainActor (RecentProfileSearch) -> Void
    let onSelectSavedSearch: @MainActor (SavedSearch) -> Void
    let onSeeAllSavedSearches: @MainActor () -> Void
    let onUpdateSearchText: @MainActor (String) -> Void

    @Environment(\.catbirdTheme) private var theme

    private var trimmedText: String {
      bridgeState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSearchHistory: Bool {
      !viewModel.recentProfileSearches.isEmpty
        || (!viewModel.recentSearchEntries.isEmpty && appState.atProtoClient != nil)
    }

    var body: some View {
      VStack(spacing: 0) {
        SearchOperatorChipBar(
          searchText: bridgeState.searchText,
          isSignedIn: appState.isAuthenticated && !appState.userDID.isEmpty,
          recentProfiles: viewModel.recentProfileSearches,
          client: appState.atProtoClient,
          primaryLanguageSetting: appState.appSettings.primaryLanguage,
          onUpdateQuery: onUpdateSearchText
        )

        List {
          if trimmedText.isEmpty {
            CommunitySearchLink(action: onBrowseCommunities)
              .modifier(SearchSuggestionRowModifier())
          }
          if !trimmedText.isEmpty {
            typeaheadContent(trimmed: trimmedText)
          } else if hasSearchHistory || !viewModel.savedSearches.isEmpty {
            if !viewModel.recentProfileSearches.isEmpty {
              RecentProfilesSection(
                profiles: viewModel.recentProfileSearches,
                onSelect: onSelectRecentProfile,
                onClear: { viewModel.clearRecentProfileSearches() }
              )
              .modifier(SearchSuggestionRowModifier())
            }

            if !viewModel.recentSearchEntries.isEmpty, appState.atProtoClient != nil {
              RecentSearchesSection(
                entries: viewModel.recentSearchEntries,
                onSelect: onApplyRecentSearch,
                onFill: onFillRecentSearch,
                onDelete: { viewModel.deleteRecentSearch($0) },
                onClear: { viewModel.clearRecentSearches() }
              )
            }

            if !viewModel.savedSearches.isEmpty, appState.atProtoClient != nil {
              savedSearchesSection
            }
          } else {
            SearchHistoryEmptyHint()
              .modifier(SearchSuggestionRowModifier())
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(
          SearchSuggestionsOverlayGate.suggestionsBackground(
            suggestionsFillPage: SearchSuggestionsOverlayGate.suggestionsFillPage
          )
        )
        .background(theme.surface(.canvas))
        .scrollDismissesKeyboard(.interactively)
      }
      .background(theme.surface(.canvas))
      .accessibilityIdentifier("search.suggestionsOverlay")
    }

    @ViewBuilder
    private func typeaheadContent(trimmed: String) -> some View {
      let matchingRecent =
        appState.atProtoClient != nil ? viewModel.matchingRecentSearches(for: trimmed, limit: 3) : []
      let profiles = viewModel.typeaheadProfiles

      submitAndAskCatbirdRows(trimmed: trimmed, hasMoreRows: !matchingRecent.isEmpty || !profiles.isEmpty)
      matchingRecentRows(matchingRecent)
      if !profiles.isEmpty {
        typeaheadProfilesSection(profiles)
      }
    }

    private func matchingRecentRows(_ entries: [RecentSearchEntry]) -> some View {
      ForEach(entries) { entry in
        VStack(spacing: 0) {
          Button {
            onApplyRecentSearch(entry)
          } label: {
            SearchSuggestionRow(systemImage: "clock.arrow.circlepath", tint: theme.text(.secondary)) {
              Text(entry.query)
                .foregroundStyle(theme.text(.primary))
            }
          }
          .buttonStyle(.plain)
          .accessibilityHint("Recent search")

          CatbirdHairline(extent: .leadingInset(Space.x5l))
        }
        .modifier(SearchSuggestionRowModifier())
      }
    }

    private func typeaheadProfilesSection(_ profiles: [AppBskyActorDefs.ProfileViewBasic]) -> some View {
      let lastProfileDID = profiles.last?.did
      return VStack(alignment: .leading, spacing: 0) {
        Text("Profiles")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.md)
          .padding(.bottom, Space.xs)

        ForEach(profiles, id: \.did) { profile in
          VStack(spacing: 0) {
            Button {
              onSelectProfile(profile)
            } label: {
              profileRow(profile)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if profile.did != lastProfileDID {
              CatbirdHairline(extent: .leadingInset(Space.x6l))
            }
          }
        }
      }
      .modifier(SearchSuggestionRowModifier())
    }

    private var savedSearchesSection: some View {
      Section {
        ForEach(viewModel.savedSearches.prefix(5)) { savedSearch in
          Button {
            onSelectSavedSearch(savedSearch)
          } label: {
            HStack(spacing: Space.md) {
              Image(systemName: "bookmark.fill")
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.hue(.thistle).ink)
                .frame(width: Space.xxl)
                .accessibilityHidden(true)

              VStack(alignment: .leading, spacing: Space.hairline) {
                Text(savedSearch.name)
                  .appFont(AppTextRole.body)
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(1)
                Text(savedSearch.query)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
                  .lineLimit(1)
              }

              Spacer(minLength: Space.xs)

              if let scope = savedSearch.contentType, scope != .top {
                CatbirdBadge(Text(scope.localizedScopeTitle), tone: .neutral)
              }
            }
            .padding(.horizontal, Space.screenMargin)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .modifier(SearchSuggestionRowModifier())
        }
      } header: {
        HStack {
          Text("Saved Searches")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
          Spacer()
          if viewModel.savedSearches.count > 5 {
            Button("See All", action: onSeeAllSavedSearches)
              .appFont(AppTextRole.footnote.weight(.semibold))
              .foregroundStyle(theme.accentText)
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
      }
    }
  }

  extension SearchSuggestionsOverlayView {
    fileprivate func profileRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
      HStack(spacing: Space.md) {
        AsyncProfileImage(
          url: URL(string: profile.avatar?.uriString() ?? ""),
          displayName: profile.displayName,
          handle: profile.handle.description,
          size: ControlHeight.minHitTarget,
          did: profile.did.didString(),
          labels: profile.labels
        )
        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.xs) {
            Text(profile.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(profile.handle)")
              .appFont(AppTextRole.body.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)

            if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
              VerificationBadgeView(kind: badgeKind)
                .appFont(AppTextRole.subheadline)
            }
            if AutomationBadge.isSelfDeclared(labels: profile.labels, authorDID: profile.did) {
              AutomationBadgeView()
                .layoutPriority(1)
            }
          }

          HStack(spacing: Space.xs) {
            Text(verbatim: "@\(profile.handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)

            if profile.viewer?.followedBy != nil {
              FollowsBadgeView()
            }
          }
        }
        Spacer(minLength: Space.sm)
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .frame(minHeight: AvatarSize.xl)
      .accessibilityElement(children: .combine)
    }
  }

  extension SearchSuggestionsOverlayView {
    fileprivate func submitAndAskCatbirdRows(trimmed: String, hasMoreRows: Bool) -> some View {
      VStack(spacing: 0) {
        if let parsedATProto = ATProtoURIResolver.parse(trimmed) {
          ATProtoURISuggestionRow(parsed: parsedATProto, onActivate: onOpenATProtoURI)
          CatbirdHairline(extent: .leadingInset(Space.screenMargin))
        }

        Button(action: onCommitSearch) {
          SearchSuggestionRow(systemImage: "magnifyingglass", tint: theme.accentChrome) {
            Text(
              "Search for “\(trimmed)”",
              comment: "Search suggestion row to submit the typed query"
            )
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(theme.accentText)
          }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search.suggestion.submit")

        if canUseAskCatbird {
          CatbirdHairline(extent: .leadingInset(Space.screenMargin))
          Button {
            onAskCatbird(trimmed)
          } label: {
            SearchSuggestionRow(systemImage: "sparkles", tint: theme.accentChrome) {
              Text(
                "Ask Catbird “\(trimmed)”",
                comment: "Search suggestion row to ask Catbird about the typed query"
              )
              .appFont(AppTextRole.body.weight(.medium))
              .foregroundStyle(theme.accentText)
            }
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("search.suggestion.askCatbird")
        }

        if hasMoreRows {
          CatbirdHairline(extent: .leadingInset(Space.screenMargin))
        }
      }
      .modifier(SearchSuggestionRowModifier())
    }
  }
#endif
