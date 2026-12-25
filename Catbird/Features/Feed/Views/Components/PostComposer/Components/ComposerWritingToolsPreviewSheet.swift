//
//  ComposerWritingToolsPreviewSheet.swift
//  Catbird
//

import Foundation
import OSLog
import SwiftUI

struct ComposerWritingToolsRequest: Identifiable, Equatable, Sendable {
  let id: UUID
  let mode: ComposerWritingMode
  let originalDraft: String
  let isPublicDestination: Bool
  let expectedAccountDID: String

  init(
    id: UUID = UUID(),
    mode: ComposerWritingMode,
    originalDraft: String,
    isPublicDestination: Bool,
    expectedAccountDID: String
  ) {
    self.id = id
    self.mode = mode
    self.originalDraft = originalDraft
    self.isPublicDestination = isPublicDestination
    self.expectedAccountDID = expectedAccountDID
  }

  var navigationTitle: LocalizedStringResource {
    switch mode {
    case .tightenTo300:
      LocalizedStringResource("Tighten Post", comment: "Sheet title for tightening a composer draft to fit 300 characters.")
    case .splitIntoThread:
      LocalizedStringResource("Split Into Thread", comment: "Sheet title for splitting a composer draft into a multi-post thread.")
    case .summarizeURL:
      LocalizedStringResource("Summarize Link", comment: "Sheet title for summarizing an attached URL in the post composer.")
    }
  }

  var loadingLabel: LocalizedStringResource {
    switch mode {
    case .tightenTo300:
      LocalizedStringResource("Tightening draft…", comment: "Progress message while Ask Catbird tightens a post draft.")
    case .splitIntoThread:
      LocalizedStringResource("Splitting into a thread…", comment: "Progress message while Ask Catbird splits a draft into thread posts.")
    case .summarizeURL:
      LocalizedStringResource("Summarizing attached link…", comment: "Progress message while Ask Catbird summarizes an attached URL.")
    }
  }
}

/// Pure gating helper for Post Composer Writing Tools so UI eligibility rules stay unit-testable.
enum ComposerWritingToolsEligibility {
  static func canUseWritingTools(
    isCopilotAvailable: Bool,
    isSettingEnabled: Bool,
    destination: CircleDestination,
    accountDID: String,
    isAccountSwitchSuspended: Bool,
    allowsGeneralContent: Bool
  ) -> Bool {
    isCopilotAvailable
      && isSettingEnabled
      && destination == .public
      && !accountDID.isEmpty
      && !isAccountSwitchSuspended
      && allowsGeneralContent
  }

  static func canTighten(characterCount: Int) -> Bool {
    characterCount > 180
  }

  static func canSplitIntoThread(characterCount: Int, allowsThreads: Bool) -> Bool {
    characterCount > 240 && allowsThreads
  }

  static func canSummarizeAttachedLink(selectedEmbedURL: String?, hasURLCard: Bool) -> Bool {
    guard let selectedEmbedURL, !selectedEmbedURL.isEmpty, hasURLCard else { return false }
    guard let url = URL(string: selectedEmbedURL) else { return false }
    return (try? WebFetchURLPolicy.validate(url)) != nil
  }

  static func showsOverflowRescueChips(
    canUseTools: Bool,
    characterCount: Int
  ) -> Bool {
    canUseTools && characterCount > 300
  }
}

/// Captures exact composer state before a Writing Tools mutation so UndoManager restores
/// both single-post text replacements and 1-post → multi-post thread splits verbatim.
struct ComposerWritingUndoSnapshot {
  let postText: String
  let isThreadMode: Bool
  let isThread: Bool
  let threadEntries: [ThreadEntry]
  let currentThreadIndex: Int
}

@MainActor
enum ComposerWritingToolsApplier {
  static func captureSnapshot(from vm: PostComposerViewModel) -> ComposerWritingUndoSnapshot {
    vm.updateCurrentThreadEntry()
    return ComposerWritingUndoSnapshot(
      postText: vm.postText,
      isThreadMode: vm.isThreadMode,
      isThread: vm.isThread,
      threadEntries: vm.threadEntries,
      currentThreadIndex: vm.currentThreadIndex
    )
  }

  static func apply(
    _ result: ComposerWritingResult,
    to vm: PostComposerViewModel,
    undoManager: UndoManager?
  ) {
    guard vm.destination == .public else { return }
    let before = captureSnapshot(from: vm)

    switch result {
    case .singlePost(let suggested, _):
      vm.postText = suggested
      if vm.isThreadMode {
        vm.updateCurrentThreadEntry()
      }

    case .thread(let posts, _):
      guard posts.count >= 2, vm.allowsThreads else { return }
      let languages = vm.selectedLanguages
      let links = linkFacets(vm.activeLinkFacets, in: posts)
      let remainder = zip(posts, links).dropFirst().map { text, links -> ThreadEntry in
        var entry = ThreadEntry()
        entry.text = text
        entry.linkFacets = links
        entry.selectedLanguages = languages
        return entry
      }
      if !vm.isThreadMode {
        vm.enterThreadMode()
        vm.updateCurrentThreadEntry()
        guard !vm.threadEntries.isEmpty else { return }
        var first = vm.threadEntries[0]
        first.text = posts[0]
        first.linkFacets = links[0]
        vm.threadEntries = [first] + remainder
        vm.currentThreadIndex = 0
        vm.isThreadMode = true
        vm.isThread = true
        vm.loadEntryState()
      } else {
        vm.updateCurrentThreadEntry()
        let activeIndex = min(max(0, vm.currentThreadIndex), max(0, vm.threadEntries.count - 1))
        guard vm.threadEntries.indices.contains(activeIndex) else { return }
        vm.threadEntries[activeIndex].text = posts[0]
        vm.threadEntries[activeIndex].linkFacets = links[0]
        vm.threadEntries.insert(contentsOf: remainder, at: activeIndex + 1)
        vm.currentThreadIndex = activeIndex
        vm.isThread = vm.threadEntries.count > 1
        vm.loadEntryState()
      }
    }

    registerUndo(snapshot: before, on: vm, undoManager: undoManager)
  }

  /// The added links of a text that was split, for each post those on its own words. The posts in a row
  /// read like the old text, so a link finds its words even when another post has the same ones.
  private static func linkFacets(
    _ links: [RichTextFacetUtils.LinkFacet],
    in posts: [String]
  ) -> [[RichTextFacetUtils.LinkFacet]] {
    let placed = links.compactMap { $0.placed(in: posts.joined(separator: "\n")) }
    var start = 0
    return posts.map { post in
      let range = NSRange(location: start, length: post.utf16.count)
      start = NSMaxRange(range) + 1
      return
        placed
        .filter { $0.range.location >= range.location && NSMaxRange($0.range) <= NSMaxRange(range) }
        .map { $0.moved(by: -range.location) }
    }
  }

  static func restore(
    _ snapshot: ComposerWritingUndoSnapshot,
    to vm: PostComposerViewModel,
    undoManager: UndoManager?
  ) {
    let redoSnapshot = captureSnapshot(from: vm)

    vm.threadEntries = snapshot.threadEntries.isEmpty ? [ThreadEntry()] : snapshot.threadEntries
    vm.currentThreadIndex = min(max(0, snapshot.currentThreadIndex), vm.threadEntries.count - 1)
    vm.isThreadMode = snapshot.isThreadMode
    vm.isThread = snapshot.isThread
    vm.loadEntryState()
    if vm.postText != snapshot.postText {
      vm.postText = snapshot.postText
      if vm.isThreadMode {
        vm.updateCurrentThreadEntry()
      }
    }

    registerUndo(snapshot: redoSnapshot, on: vm, undoManager: undoManager)
  }

  private static func registerUndo(
    snapshot: ComposerWritingUndoSnapshot,
    on vm: PostComposerViewModel,
    undoManager: UndoManager?
  ) {
    guard let undoManager else { return }
    nonisolated(unsafe) let capturedUndoManager = undoManager
    undoManager.registerUndo(withTarget: vm) { target in
      MainActor.assumeIsolated {
        Self.restore(snapshot, to: target, undoManager: capturedUndoManager)
      }
    }
    undoManager.setActionName(
      String(localized: "Writing Tools", comment: "Undo action name after applying Ask Catbird Writing Tools in composer.")
    )
  }
}

struct ComposerWritingToolsPreviewSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let request: ComposerWritingToolsRequest
  let onApply: (ComposerWritingResult) -> Void

  @State private var isLoading = true
  @State private var result: ComposerWritingResult?
  @State private var errorMessage: String?
  @State private var canRetryOnDevice = false
  @State private var activeRoute: CopilotModelRoute = .onDevice
  @State private var generationTask: Task<Void, Never>?

  private var applyButtonTitle: LocalizedStringResource {
    if case .thread = result {
      return LocalizedStringResource("Apply Thread", comment: "Primary button applying a Writing Tools thread split in the composer.")
    }
    return LocalizedStringResource("Replace Draft", comment: "Primary button applying a Writing Tools rewritten draft in the composer.")
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          if isLoading {
            loadingView
          } else if let errorMessage {
            errorView(errorMessage)
          } else if let result {
            resultContent(result)
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .navigationTitle(request.navigationTitle)
      .modifier(WritingToolsInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) {
            generationTask?.cancel()
            dismiss()
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
    .task(id: request.id) {
      startRewrite(routeOverride: nil)
    }
    .onDisappear {
      generationTask?.cancel()
    }
    .accessibilityIdentifier("composer-writing-tools-sheet")
  }

  private var loadingView: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        ProgressView()
          .controlSize(.small)
        Text(request.loadingLabel)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      if !request.originalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        originalDraftCard
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
  }

  private func errorView(_ message: String) -> some View {
    AskCatbirdNoticeCard(
      tone: .warning,
      systemImage: "exclamationmark.circle",
      message: Text(message),
      trailing: { EmptyView() },
      actions: {
        FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
          Button("Try Again") {
            startRewrite(routeOverride: activeRoute)
          }
          .buttonStyle(.catbird(.primary, size: .sm))

          if canRetryOnDevice {
            Button("Use On Device") {
              startRewrite(routeOverride: .onDevice)
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
          }

          Button("Cancel") {
            dismiss()
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
        }
      }
    )
  }

  @ViewBuilder
  private func resultContent(_ writingResult: ComposerWritingResult) -> some View {
    switch writingResult {
    case .singlePost(let suggested, let route):
      AskCatbirdRouteBadge(route: route)

      if !request.originalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        originalDraftCard
      } else if case .summarizeURL(let url) = request.mode, let host = url.host {
        Text(host)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        HStack {
          Text("Suggested")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
          Spacer(minLength: Space.xs)
          CatbirdBadge(
            Text(verbatim: "\(suggested.count)/300"),
            tone: suggested.count <= 280 ? .neutral : .warning
          )
        }
        Text(suggested)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdCard(.panel)

      actionButtons(for: writingResult)

    case .thread(let posts, let route):
      HStack {
        AskCatbirdRouteBadge(route: route)
        Spacer(minLength: Space.xs)
        CatbirdBadge(
          Text("\(posts.count) posts", comment: "Post count badge for a thread split preview in Writing Tools."),
          tone: .neutral
        )
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        ForEach(Array(posts.enumerated()), id: \.offset) { index, postText in
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
              Text("\(index + 1) of \(posts.count)", comment: "Post position label in Writing Tools thread split preview.")
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(theme.text(.secondary))
              Spacer(minLength: Space.xs)
              CatbirdBadge(
                Text(verbatim: "\(postText.count)/300"),
                tone: postText.count <= 280 ? .neutral : .warning
              )
            }
            Text(postText)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
          }
          .padding(Space.md)
          .frame(maxWidth: .infinity, alignment: .leading)
          .catbirdCard(.embed)
        }
      }

      actionButtons(for: writingResult)
    }
  }

  private var originalDraftCard: some View {
    let trimmed = request.originalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    return VStack(alignment: .leading, spacing: Space.xs) {
      HStack {
        Text("Original")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
        Spacer(minLength: Space.xs)
        CatbirdBadge(
          Text(verbatim: "\(trimmed.count)/300"),
          tone: trimmed.count > 300 ? .danger : .neutral
        )
      }
      Text(trimmed)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(4)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface(.card))
    .catbirdClip(.md)
  }

  private func actionButtons(for writingResult: ComposerWritingResult) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        applyButton(for: writingResult)
        tryAgainButton
        cancelButton
      }
      VStack(alignment: .leading, spacing: Space.sm) {
        applyButton(for: writingResult)
        HStack(spacing: Space.sm) {
          tryAgainButton
          cancelButton
        }
      }
    }
  }

  private func applyButton(for writingResult: ComposerWritingResult) -> some View {
    Button {
      guard !request.expectedAccountDID.isEmpty,
            appState.userDID == request.expectedAccountDID,
            !appState.isAccountSwitchSuspended,
            request.isPublicDestination else {
        errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
        canRetryOnDevice = false
        result = nil
        return
      }
      onApply(writingResult)
      PlatformHaptics.selection()
      dismiss()
    } label: {
      Text(applyButtonTitle)
    }
    .buttonStyle(.catbird(.primary, size: .md))
  }

  private var tryAgainButton: some View {
    Button("Try Again") {
      startRewrite(routeOverride: activeRoute)
    }
    .buttonStyle(.catbird(.tonal, size: .md))
  }

  private var cancelButton: some View {
    Button("Cancel") {
      dismiss()
    }
    .buttonStyle(.catbird(.quiet, size: .md))
  }

  @MainActor
  private func startRewrite(routeOverride: CopilotModelRoute?) {
    generationTask?.cancel()
    errorMessage = nil
    canRetryOnDevice = false
    result = nil
    isLoading = true

    generationTask = Task { @MainActor in
      guard !request.expectedAccountDID.isEmpty,
            appState.userDID == request.expectedAccountDID,
            !appState.isAccountSwitchSuspended else {
        isLoading = false
        errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
        return
      }

      guard request.isPublicDestination else {
        isLoading = false
        errorMessage = UserFacingError.message(for: AskCatbirdAmbientError.privateContentExcluded)
        return
      }

      do {
        try appState.ageAccess.require(.generalContent)
      } catch {
        isLoading = false
        Logger(subsystem: "blue.catbird", category: "WritingTools")
          .error("Age access check failed for Writing Tools: \(error.localizedDescription, privacy: .public)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "use Writing Tools", comment: "Action phrase when age verification blocks Writing Tools")
        )
        return
      }

      let status = await CopilotTurnRecoveryHelper.awaitBoundedCloudStatus {
        await CopilotCloudStatus.current()
      }
      guard !Task.isCancelled else { return }

      let route = CopilotTurnRecoveryHelper.effectiveRouteForTurn(
        accountDID: request.expectedAccountDID,
        preference: CopilotRoutePreference(),
        cloudStatus: status,
        routeOverride: routeOverride,
        selectedImageID: nil
      )
      activeRoute = route

      #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        do {
          let generated = try await appState.blueskyAgent.rewriteComposerDraft(
            request.originalDraft,
            mode: request.mode,
            isPublicDestination: request.isPublicDestination,
            route: route
          )
          guard !Task.isCancelled,
                appState.userDID == request.expectedAccountDID,
                !appState.isAccountSwitchSuspended else { return }
          result = generated
          isLoading = false
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled,
                appState.userDID == request.expectedAccountDID,
                !appState.isAccountSwitchSuspended else { return }
          isLoading = false
          Logger(subsystem: "blue.catbird", category: "WritingTools")
            .error("Writing Tools rewrite failed: \(error.localizedDescription, privacy: .public)")
          errorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "rewrite your draft", comment: "Action phrase when Writing Tools draft rewrite fails")
          )
          canRetryOnDevice = route == .privateCloudCompute
            && (error is CopilotCloudTurnError || error is CopilotCloudUnavailableError)
        }
      } else {
        isLoading = false
        errorMessage = String(localized: "Writing Tools require iOS 26 or later.", comment: "Error when OS does not support Ask Catbird Writing Tools.")
      }
      #else
      isLoading = false
      errorMessage = String(localized: "Writing Tools aren’t available on this device.", comment: "Error when FoundationModels is unavailable for Writing Tools.")
      #endif
    }
  }
}

private struct WritingToolsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
