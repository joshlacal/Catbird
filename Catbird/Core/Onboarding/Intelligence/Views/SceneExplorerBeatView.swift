import PetrelCatbird
import SwiftUI

/// Browse first. Only an explicit choice on a preview can add a community.
struct SceneExplorerBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  let viewerDID: String
  let onSkip: (() -> Void)?

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var presentationID = UUID()
  @State private var preview: CommunityIdentity?
  @State private var returnToID: Int?
  @AccessibilityFocusState private var focusedCommunityID: Int?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.md) {
        header
        if viewModel.catalogVersion.isEmpty || viewModel.catalogNeedsRefresh {
          catalogState
        } else {
          if !viewModel.selectedCommunities.isEmpty {
            selection
          }
          searchField
          filters
          results
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
      .frame(maxWidth: 740)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    // Keep this on the scroll view. An identifier outside the inset also replaces Continue’s identifier.
    .accessibilityIdentifier("intel.beat.explorer")
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if viewModel.canAdvanceFromExplorer && !viewModel.catalogVersion.isEmpty {
        continueBar
      }
    }
    .sheet(
      item: $preview,
      onDismiss: {
        viewModel.closePeek()
        focusedCommunityID = returnToID
      },
      content: { item in
        ScenePeekSheet(id: item, viewModel: viewModel)
          .catbirdSheetChrome(detents: [.large])
      }
    )
    .onChange(of: viewModel.activePeek?.id, initial: true) { _, id in
      if let id { openPreview(id) }
    }
    .onChange(of: viewModel.catalogNeedsRefresh) { _, needsRefresh in
      if needsRefresh {
        returnToID = nil
        preview = nil
      }
    }
    .onDisappear {
      presentationID = UUID()
      viewModel.cancelExplorerRequests()
    }
  }

  private var checkAccess: @MainActor () -> Bool {
    let current = appState.communityAccessCheck(for: viewerDID)
    let token = presentationID
    return { current() && !appState.isTransitioningAccounts && token == presentationID }
  }

  private func openPreview(_ communityID: Int) {
    guard !viewModel.catalogNeedsRefresh, !viewModel.catalogVersion.isEmpty else { return }
    returnToID = communityID
    preview = CommunityIdentity(
      viewerDID: viewerDID, catalogVersion: viewModel.catalogVersion, communityID: communityID
    )
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      CatbirdSectionHeader(
        "Choose communities",
        subtitle: "Explore public Bluesky conversations. Choose any community to see feeds and people you can review.",
        style: .prominent
      )
      DisclosureGroup {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(
            "Catbird sends searches and related terms to its services. For suggestions it can also send identifiers of accounts you follow or exclude, selected communities and their priorities."
          )
          Text(
            "Choosing a community doesn’t update your interests or follow anyone. Public follows and feed pins need your approval. Feed pins and interest preferences can sync with your account."
          )
          Text("Saved community shortcuts stay on this device. Opening one requests the latest content.")
        }
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
      } label: {
        Label("How suggestions work", systemImage: "info.circle")
          .appFont(AppTextRole.footnote.weight(.medium))
          .foregroundStyle(theme.accentText)
          .frame(minHeight: ControlHeight.minHitTarget)
      }
      .accessibilityIdentifier("intel.explorer.privacy")
    }
  }

  @ViewBuilder
  private var catalogState: some View {
    if !viewModel.isLoadingCatalog && (viewModel.catalogNeedsRefresh || viewModel.errorBannerMessage != nil) {
      CommunityCatalogRetryNotice(viewModel: viewModel, viewerDID: viewerDID)
      if let onSkip {
        Button("Skip setup", action: onSkip)
          .buttonStyle(.catbird(.quiet))
          .accessibilityIdentifier("intel.explorer.skip")
      }
    } else {
      progress("Loading communities…")
    }
  }

  private var selection: some View {
    DisclosureGroup {
      ForEach(viewModel.selectedCommunities, id: \.communityId) { community in
        HStack(spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(verbatim: community.title)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
            Text(verbatim: community.description)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          CatbirdIconButton(
            systemImage: "minus.circle", label: Text("Remove \(community.title)"),
            size: .md, style: .quiet, action: { viewModel.removeSelection(communityId: community.communityId) }
          )
          .accessibilityIdentifier("intel.explorer.remove.\(community.communityId)")
        }
      }
    } label: {
      Label("Your choices", systemImage: "checkmark.circle")
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.accentText)
        .frame(minHeight: ControlHeight.minHitTarget)
    }
    .accessibilityIdentifier("intel.explorer.choices")
  }
}

extension SceneExplorerBeatView {
  private var searchField: some View {
    CatbirdTextField(
      text: Binding(get: { viewModel.searchQuery }, set: { viewModel.updateSearchQuery($0, ifCurrent: checkAccess) }),
      prompt: String(localized: "Search communities"),
      leadingSystemImage: "magnifyingglass",
      autocorrectionDisabled: true,
      submitLabel: .search,
      onSubmit: { Task { [checkAccess] in await viewModel.performSearchNow(ifCurrent: checkAccess) } }
    )
    .accessibilityIdentifier("intel.search.field")
  }

  private var filters: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.md) {
        resultsTitle.fixedSize()
        Spacer(minLength: 0)
        categoryMenu.fixedSize()
      }
      VStack(alignment: .leading, spacing: Space.sm) {
        categoryMenu
        resultsTitle
      }
    }
  }

  private var resultsTitle: some View {
    Group {
      if viewModel.trimmedSearchQuery.isEmpty && viewModel.selectedMacroCategory == .all
        && viewModel.selectedSceneSlug == nil && !viewModel.setupPages.hasListed
      {
        Text("Featured")
      } else {
        Text("Communities")
      }
    }
    .appFont(AppTextRole.sectionHeading)
    .foregroundStyle(theme.text(.primary))
    .accessibilityAddTraits(.isHeader)
  }

  private var categoryMenu: some View {
    Menu {
      Picker(
        "Category",
        selection: Binding(
          get: { viewModel.selectedMacroCategory },
          set: { category in
            Task { [checkAccess] in await viewModel.selectMacroCategory(category, ifCurrent: checkAccess) }
          }
        )
      ) {
        ForEach(OnboardingMacroCategory.allCases) { category in
          Label(category.title, systemImage: category.symbolName)
            .tag(category)
        }
      }
    } label: {
      Label {
        Text(viewModel.selectedMacroCategory.title)
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "line.3.horizontal.decrease")
      }
      .appFont(AppTextRole.subheadline.weight(.medium))
      .foregroundStyle(theme.accentText)
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    }
    .accessibilityLabel("Category")
    .accessibilityValue(viewModel.selectedMacroCategory.title)
    .accessibilityIdentifier("intel.explorer.category")
  }

  @ViewBuilder
  private var results: some View {
    if let guidance = viewModel.searchGuidance {
      CatbirdNotice(tone: .info, message: Text(guidance))
        .accessibilityIdentifier("intel.explorer.searchGuidance")
    } else if viewModel.isSearching {
      progress("Searching communities…")
    } else if let searchError = viewModel.searchErrorMessage {
      CatbirdNotice(
        tone: .warning, message: Text(searchError), actionTitle: Text("Try Again"),
        action: { Task { [checkAccess] in await viewModel.performSearchNow(ifCurrent: checkAccess) } }
      )
    } else {
      if let message = viewModel.errorBannerMessage {
        CatbirdNotice(tone: .warning, message: Text(message))
      }
      if viewModel.displayedCommunities.isEmpty
        && (viewModel.setupPages.phase == .exhausted || viewModel.setupPages.phase == .idle)
      {
        CatbirdNotice(
          tone: .info, title: "No communities found",
          message: "Try a different search or category."
        )
      } else {
        ForEach(viewModel.displayedCommunities, id: \.communityId) { community in
          VStack(spacing: 0) {
            CommunityCardTileView(
              community: community, isSelected: viewModel.selectionWeight(for: community.communityId) > 0,
              onPeek: { openPreview(community.communityId) }
            )
            .accessibilityFocused($focusedCommunityID, equals: community.communityId)
            CatbirdHairline()
          }
        }
      }
      CommunitySetupPageControl(viewModel: viewModel, ifCurrent: checkAccess) { firstID in
        focusedCommunityID = firstID
      }
    }
  }

  private func progress(_ label: LocalizedStringKey) -> some View {
    VStack(spacing: Space.sm) {
      BirdSpinner(mood: .thinking)
      Text(label)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.lg)
  }

  private var continueBar: some View {
    VStack(spacing: Space.xs) {
      CatbirdHairline()
      if typeSize.isAccessibilitySize {
        Button("Continue", action: advance)
          .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
          .accessibilityIdentifier("intel.orbit.continue")
          .accessibilityHint("Choose feeds and people to review")
          .padding(.horizontal, Space.screenMargin)
      } else {
        TopicSelectionActions(
          headline: selectionTitle, hint: String(localized: "Next, choose feeds and people"),
          canContinue: true, advance: advance
        )
        .padding(.horizontal, Space.screenMargin)
        .frame(maxWidth: 740)
      }
    }
    .padding(.bottom, Space.xs)
    .background(theme.surface(.canvas))
  }

  private var selectionTitle: String {
    switch viewModel.selectedCount {
    case 0: String(localized: "Your choices")
    case 1: String(localized: "1 community")
    default: String(localized: "\(viewModel.selectedCount) communities")
    }
  }

  private func advance() {
    Task { await viewModel.advanceFromExplorerToSetup() }
  }
}

/// Use the available width for the instructions when they don't fit beside Continue.
struct TopicSelectionActions: View {
  let headline: String
  let hint: String
  let canContinue: Bool
  let advance: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.md) {
        instructions.fixedSize()
        Spacer(minLength: .zero)
        continueButton(fullWidth: false).fixedSize()
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        instructions
        continueButton(fullWidth: true)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var instructions: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(headline)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      Text(hint)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .multilineTextAlignment(.leading)
  }

  private func continueButton(fullWidth: Bool) -> some View {
    Button(action: advance) {
      HStack(spacing: Space.xs) {
        Text("Continue", comment: "Primary button to continue to Feeds & Accounts step.")
        Image(systemName: "arrow.forward")
      }
    }
    .buttonStyle(.catbird(.primary, size: .md, fullWidth: fullWidth))
    .disabled(!canContinue)
    .accessibilityIdentifier("intel.orbit.continue")
  }
}

/// Shared by the explorer and the recommendations sheet. Retry must stay with the same viewer.
struct CommunityCatalogRetryNotice: View {
  let viewModel: SceneOnboardingViewModel
  let viewerDID: String

  @Environment(AppState.self) private var appState

  var body: some View {
    CatbirdNotice(
      tone: .warning,
      message: Text(viewModel.errorBannerMessage ?? String(localized: "Reload communities to choose again.")),
      actionTitle: viewModel.catalogNeedsRefresh ? Text("Reload communities") : Text("Try Again"),
      action: {
        Task { [appState] in
          await viewModel.reloadInitialCatalog {
            !viewerDID.isEmpty && viewerDID == appState.userDID && !appState.isAccountSwitchSuspended
              && !appState.isTransitioningAccounts
          }
        }
      }
    )
    .accessibilityIdentifier(viewModel.catalogNeedsRefresh ? "intel.catalog.reload" : "intel.explorer.retry")
  }
}
