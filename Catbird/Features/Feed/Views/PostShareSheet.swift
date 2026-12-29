import SwiftUI

/// Sends a post to a chat without leaving the feed.
///
/// Chats come first, encrypted ones marked with a lock. Picking one swaps the quiet row
/// underneath for an optional message and Send.
struct PostShareSheet: View {
  let model: PostShareModel
  let directory: PostShareDirectory
  let people: ShareRecipientSelectionModel
  let quickActions: [PostShareQuickAction]
  /// Opens the encrypted session and lists its chats. Only ever called from a tap.
  let showEncryptedChats: () -> Void
  var reloadBlueskyChats: () -> Void = {}
  let onQuickAction: (PostShareQuickAction) -> Void
  let onDone: () -> Void

  /// Search, two rows of chats and the bottom bar.
  private static let compactDetent = PresentationDetent.height(430)
  private static let columns = [
    GridItem(.adaptive(minimum: AvatarSize.xl + Space.md), spacing: Space.sm, alignment: .top)
  ]

  @State private var query = ""
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var isSearching: Bool { !PostShareTarget.searchTerm(query).isEmpty }
  private var usesRows: Bool { isSearching || dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    ScrollView {
      Group {
        if isSearching {
          PostShareSearchResults(
            query: query,
            model: model,
            directory: directory,
            people: people,
            showEncryptedChats: showEncryptedChats
          )
        } else if directory.showsPlaceholders {
          placeholders
        } else {
          recents
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .scrollDismissesKeyboard(.interactively)
    .accessibilityIdentifier("postShareSheet")
    .modifier(PostShareBars(top: { searchField }, bottom: { bottomBar }))
    .catbirdSheetChrome(
      detents: usesRows ? [.large] : [Self.compactDetent, .large],
      prefersLiquidGlass: true
    )
    .modifier(PostShareSheetFrameModifier())
    .catbirdAnimation(MotionIntent.enter, value: model.selectedTargets.map(\.id))
    .catbirdAnimation(MotionIntent.enter, value: model.isSending)
    .catbirdAnimation(MotionIntent.enter, value: model.inlineErrorMessage)
    .catbirdAnimation(MotionIntent.enter, value: directory.showsPlaceholders)
    .catbirdAnimation(MotionIntent.enter, value: directory.encrypted)
    .task(id: query) { await people.searchRecipients(PostShareTarget.searchTerm(query)) }
    .onChange(of: model.didFinishSending) { _, finished in
      if finished { onDone() }
    }
    .onChange(of: model.failureRevision) { _, _ in
      if let message = model.inlineErrorMessage {
        AccessibilityNotification.Announcement(message).post()
      }
    }
    .onDisappear {
      model.sheetClosed()
      people.cancel()
    }
  }

  // MARK: - Bars

  private var searchField: some View {
    HStack(spacing: Space.sm) {
      CatbirdTextField(
        text: $query,
        prompt: String(localized: "Search chats and people", comment: "Share sheet: search field placeholder"),
        leadingSystemImage: "magnifyingglass",
        isDisabled: model.isSending,
        autocorrectionDisabled: true,
        shape: .capsule,
        submitLabel: .search
      )
      .accessibilityIdentifier("postShareSearch")

      #if os(macOS)
        CatbirdIconButton(
          systemImage: "xmark",
          label: "Close",
          size: .sm,
          style: .quiet,
          action: onDone
        )
        .accessibilityIdentifier("postShareClose")
      #endif
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.xl)
    .padding(.bottom, Space.sm)
  }

  @ViewBuilder
  private var bottomBar: some View {
    Group {
      if !model.selectedTargets.isEmpty {
        PostShareComposer(model: model, targets: model.selectedTargets)
      } else {
        PostShareQuickActions(actions: quickActions, choose: onQuickAction)
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.sm)
  }

  // MARK: - Chats

  @ViewBuilder
  private var recents: some View {
    let targets = directory.recents
    let offersEncrypted = directory.offersEncryptedUnlock
    if targets.isEmpty, !offersEncrypted, !directory.didFailBluesky {
      empty
    } else if usesRows {
      LazyVStack(alignment: .leading, spacing: 0) {
        if offersEncrypted {
          PostShareEncryptedTile(state: directory.encrypted, isRow: true, action: showEncryptedChats)
        }
        PostShareRows(targets: targets, model: model)
      }
      if directory.didFailBluesky { loadFailure }
    } else {
      LazyVGrid(columns: Self.columns, spacing: Space.lg) {
        if offersEncrypted {
          PostShareEncryptedTile(state: directory.encrypted, action: showEncryptedChats)
        }
        ForEach(targets) { target in
          PostShareTile(
            target: target,
            isSelected: model.isSelected(target),
            status: model.status(for: target)
          ) { model.toggle(target) }
        }
      }
      .disabled(model.isSending)
      if directory.didFailBluesky { loadFailure } else if targets.isEmpty { hint }
    }
  }

  private var placeholders: some View {
    LazyVGrid(columns: Self.columns, spacing: Space.lg) {
      ForEach(0..<8, id: \.self) { _ in PostSharePlaceholderTile() }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Loading chats…")
  }

  private var empty: some View {
    VStack(spacing: Space.sm) {
      Text("No chats yet", comment: "Share sheet: title when the account has no chats")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))
      hint
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.x3l)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("postShareEmpty")
  }

  /// Bluesky chats couldn't be fetched. Not the same as having none.
  private var loadFailure: some View {
    VStack(spacing: Space.xs) {
      PostShareMessage(
        text: Text("Couldn’t load your chats.", comment: "Share sheet: fetching Bluesky chats failed"))
      Button("Try Again", action: reloadBlueskyChats)
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityIdentifier("postShareReload")
    }
    .frame(maxWidth: .infinity)
  }

  private var hint: some View {
    PostShareMessage(
      text: Text(
        "Search for someone to send this post to.",
        comment: "Share sheet: hint when there are no chats to list"
      ))
  }
}

private struct PostShareSearchResults: View {
  let query: String
  let model: PostShareModel
  let directory: PostShareDirectory
  let people: ShareRecipientSelectionModel
  let showEncryptedChats: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let chats = directory.matches(query)
    let newPeople = directory.newPeople(from: people.searchResults)
    let offersEncrypted = directory.offersEncryptedUnlock
    LazyVStack(alignment: .leading, spacing: 0) {
      if offersEncrypted {
        PostShareEncryptedTile(
          state: directory.encrypted,
          isRow: true,
          inSearch: true,
          action: showEncryptedChats
        )
        .disabled(model.isSending)
        CatbirdHairline()
      }
      PostShareRows(targets: chats, model: model)
      if !newPeople.isEmpty {
        newPeopleHeader(isEncryptedUnloaded: offersEncrypted)
        PostShareRows(targets: newPeople, model: model)
      }
      if people.isSearching {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.lg)
          .accessibilityLabel("Searching…")
      } else if let error = people.errorMessage {
        PostShareMessage(text: Text(verbatim: error))
      } else if chats.isEmpty, newPeople.isEmpty {
        emptySearchMessage(offersEncrypted: offersEncrypted)
      }
    }
  }

  @ViewBuilder
  private func newPeopleHeader(isEncryptedUnloaded: Bool) -> some View {
    if isEncryptedUnloaded {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(
          "New Bluesky chat",
          comment: "Share sheet: header above people without a loaded chat while encrypted chats aren’t loaded"
        )
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        Text(
          "Messages here are not encrypted",
          comment: "Share sheet: subtitle clarifying that starting a new Bluesky chat is not encrypted"
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
      }
      .padding(.top, Space.md)
      .padding(.bottom, Space.xs)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
    } else {
      Text("New chat", comment: "Share sheet: header above people without an existing chat")
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .padding(.top, Space.md)
        .accessibilityAddTraits(.isHeader)
    }
  }

  @ViewBuilder
  private func emptySearchMessage(offersEncrypted: Bool) -> some View {
    let term = PostShareTarget.searchTerm(query)
    if !offersEncrypted {
      PostShareMessage(
        text: Text(
          "No matches for “\(term)”",
          comment: "Share sheet: search found no chats or people"))
    } else if directory.encrypted == .loading {
      PostShareMessage(
        text: Text(
          "No Bluesky matches for “\(term)”. Loading encrypted chats…",
          comment: "Share sheet: search found no Bluesky matches while encrypted chats are still loading"))
    } else {
      PostShareMessage(
        text: Text(
          "No Bluesky matches for “\(term)”. Encrypted chats haven’t been searched yet.",
          comment: "Share sheet: search found no Bluesky matches while encrypted chats are still locked"))
    }
  }
}

private struct PostShareRows: View {
  let targets: [PostShareTarget]
  let model: PostShareModel

  var body: some View {
    ForEach(targets) { target in
      PostShareRow(
        target: target,
        isSelected: model.isSelected(target),
        status: model.status(for: target)
      ) { model.toggle(target) }
      .disabled(model.isSending)
    }
  }
}

private struct PostShareMessage: View {
  let text: Text

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    text
      .appFont(AppTextRole.callout)
      .foregroundStyle(theme.text(.secondary))
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.sm)
  }
}

/// Pins the search field and the bottom bar over the scrolling chats. On iOS 26 the system
/// softens what scrolls under the search field, and cuts chats off cleanly at the bottom bar
/// so its labels stay readable. Earlier versions get the sheet's own background.
private struct PostShareBars<Top: View, Bottom: View>: ViewModifier {
  @ViewBuilder let top: Top
  @ViewBuilder let bottom: Bottom

  @Environment(\.catbirdTheme) private var theme

  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .safeAreaBar(edge: .top, spacing: 0) { top }
        .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
    } else {
      content
        .safeAreaInset(edge: .top, spacing: 0) { top.background(theme.surface(.canvas)) }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom.background(theme.surface(.canvas)) }
    }
  }
}

private struct PostShareSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 420, idealWidth: 460, minHeight: 460, idealHeight: 520)
    #else
      content
    #endif
  }
}
