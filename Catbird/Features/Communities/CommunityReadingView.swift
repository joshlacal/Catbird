import Accessibility
import Combine
import PetrelCatbird
import SwiftUI

/// Only public catalog text survives a visibility change. Keep the current
/// safety snapshot next to the resolved examples, including the review sheet.
struct CommunityReadingView: View {
  private typealias Request = CommunityReadingState.Key
  private typealias Checked = CommunityReadingState.Checked

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.communityReviewOverride) private var injected
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var reading = CommunityReadingState()
  @State private var review: Checked?
  @State private var inspection = CommunityProfileInspection()
  @Binding var restoreReviewFocus: Bool
  @AccessibilityFocusState private var isReviewFocused: Bool

  @Bindable var model: CommunityDetailModel
  // Capture the generation of these references. A delayed task must not
  // adopt a newer model generation while still holding the previous detail.
  let epoch: UInt64
  let detail: BlueCatbirdIntelGetCommunity.Output
  let service: any CatbirdIntelligenceServicing
  let path: Binding<CatbirdNavigationPath>?
  let onReady: () -> Void
  let retryResources: () -> Void
  let isSelected: Bool
  let onToggleSelection: ((BlueCatbirdIntelDefs.CommunitySummary) -> Void)?

  private var request: Request {
    Request(revision: CommunityVisibility.revision(for: appState), epoch: epoch)
  }

  var body: some View {
    let key = request
    let examples = reading.attempt(.examples, for: key)
    let feeds = reading.attempt(.feeds, for: key)
    let packs = reading.attempt(.starterPacks, for: key)
    let visible = model.acceptsExamples(from: key.epoch) ? reading.checked(for: key) : nil
    VStack(alignment: .leading, spacing: Space.lg) {
      header(visible)
        .padding(.horizontal, Space.screenMargin)
      if let visible {
        CommunityExamplesView(
          model: model, epoch: epoch,
          content: visible.content, checkedAt: visible.checkedAt,
          path: path, retry: retryResources
        )
        .onAppear(perform: onReady)
        CommunityResourceLinks(
          content: visible.content, path: path,
          openProfile: profileAction(visible), checkingProfile: inspection.checking,
          retry: { retrySuggestions(visible) }
        )
      } else {
        CommunityLoadingRow(label: "Checking examples")
      }
    }
    .disabled(inspection.checking != nil)
    .trackingModerationPolicy(of: appState)
    .onReceive(NotificationCenter.default.publisher(for: .feedPostDeleted)) { notification in
      guard accepts(key), let uri = notification.object as? String else { return }
      reading.removeDeletedPost(uri, for: key)
    }
    .onReceive(
      NotificationCenter.default.publisher(for: CommunityExampleHideStore.changed).receive(on: RunLoop.main)
    ) { _ in
      guard model.acceptsExamples(from: epoch) else { return }
      if review == nil {
        model.refreshHiddenExamples()
      } else if model.examplePreferencesChanged {
        // Don't interrupt a reviewed follow or pin in another window.
        // Dismissing the review already requires a complete recheck.
        reading.discard()
      }
    }
    .task(id: examples) { await load(examples) }
    .task(id: feeds) { await load(feeds) }
    .task(id: packs) { await load(packs) }
    .onChange(of: key.revision) { _, _ in
      inspection.cancel()
      review = nil
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { inspection.cancel() }
    }
    .onDisappear {
      inspection.cancel()
      reading.discard()
    }
    .sheet(item: $review, onDismiss: recheckAfterReview) { reviewed in
      PlatformAgeProtectedContent(operation: .generalContent) {
        if reviewed.id == request, model.acceptsExamples(from: reviewed.id.epoch),
          model.id.viewerDID == appState.userDID, !appState.isAccountSwitchSuspended
        {
          CommunityReviewView(id: model.id, community: reviewed.content, service: service)
        }
      }
      .catbirdSheetChrome()
    }
  }

  private func accepts(_ key: Request) -> Bool {
    key == request && model.acceptsExamples(from: key.epoch)
      && model.id.viewerDID == appState.userDID && appState.ageAccess.allows(.generalContent)
      && !appState.isAccountSwitchSuspended
  }

  private func load(_ job: CommunityReadingState.Attempt) async {
    var references = CommunityVisibility.Request.detail(detail)
    references.rendersNativePosts = path != nil
    await reading.load(
      job, references: references,
      isCurrent: {
        guard review == nil, accepts(job.key) else { return false }
        model.refreshHiddenExamples()
        return model.acceptsExamples(from: job.key.epoch)
      },
      resolve: { await CommunityVisibility.resolve($0, for: detail.community, service: service) })
  }

  private func retrySuggestions(_ visible: Checked) {
    guard visible.id == request, model.acceptsExamples(from: epoch), review == nil else { return }
    if visible.content.peopleFailed {
      // A refreshed member list can change the eligibility of the examples.
      retryResources()
    } else {
      reading.retrySuggestions(for: visible.id)
    }
  }

  private func profileAction(_ visible: Checked) -> ((HydratedRecommendedProfile) -> Void)? {
    let id = model.id
    guard injected == nil, let path, !visible.content.peopleFailed,
      CommunityReviewDependencies.isLive(service: service, appState: appState, viewerDID: id.viewerDID)
    else { return nil }
    let origin = path.wrappedValue
    return { person in
      Task {
        guard scenePhase == .active, visible.content.people.prefix(3).contains(person),
          CommunityReviewDependencies.isLive(service: service, appState: appState, viewerDID: id.viewerDID)
        else { return }
        let result = await inspection.verify(
          person, viewerDID: id.viewerDID, catalogVersion: id.catalogVersion,
          dependencies: .live(
            appState: appState, service: service, communityID: id.communityID,
            identity: .init(people: [person], feeds: []), purpose: .profile)
        ) {
          path.wrappedValue == origin && review == nil && visible.id == request
            && reading.checked(for: visible.id) != nil && model.acceptsExamples(from: visible.id.epoch)
        }
        switch result {
        case .open(let did):
          path.wrappedValue.append(NavigationDestination.profile(did))
        case .refresh:
          retryResources()
        case .interrupted:
          break
        }
      }
    }
  }
}

extension CommunityReadingView {
  private func header(_ visible: Checked?) -> some View {
    let summary = detail.community
    return VStack(alignment: .leading, spacing: Space.sm) {
      Text(verbatim: summary.title)
        .appFont(AppTextRole.display)
        .foregroundStyle(theme.text(.primary))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("community.title")
      if !summary.description.isEmpty && summary.description != summary.title {
        Text(verbatim: summary.description)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
      if let onToggleSelection {
        Button {
          onToggleSelection(summary)
        } label: {
          if isSelected {
            Label("Selected for setup", systemImage: "checkmark.circle.fill")
          } else {
            Label("Choose for setup", systemImage: "plus.circle")
          }
        }
        .buttonStyle(.catbird(isSelected ? .tonal : .primary, size: .lg, fullWidth: true))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? Text("Removes from this setup") : Text("Adds to this setup"))
        .accessibilityIdentifier("community.select")
      } else {
        actions(visible)
          .padding(.top, Space.xs)
        if model.isSaved {
          Text("Saved on this device. Tap Saved to remove the shortcut.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        } else {
          Text("Saving adds a private shortcut on this device. It won’t change follows or pins.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        if model.saveFailed {
          CatbirdNotice(tone: .warning, message: "Couldn’t update this shortcut. Try again.")
        }
      }
    }
  }

  @ViewBuilder
  private func actions(_ visible: Checked?) -> some View {
    if let visible, visible.canReview {
      ViewThatFits(in: .horizontal) {
        if !typeSize.isAccessibilitySize {
          HStack(spacing: Space.sm) {
            saveButton
            chooser(visible)
          }
          .fixedSize(horizontal: true, vertical: false)
        }
        VStack(spacing: Space.xs) {
          saveButton
          chooser(visible)
        }
      }
      .frame(maxWidth: .infinity)
    } else {
      saveButton
      if visible?.feedsPending == true {
        CommunityLoadingRow(label: "Checking feeds")
      }
    }
  }

  private var saveButton: some View {
    Button {
      model.toggleSaved()
      guard !model.saveFailed else { return }
      let announcement =
        model.isSaved
        ? String(localized: "Saved on this device")
        : String(localized: "Shortcut removed")
      AccessibilityNotification.Announcement(announcement).post()
    } label: {
      if model.isSaved {
        Label("Saved", systemImage: "bookmark.fill")
      } else {
        Label("Save privately", systemImage: "bookmark")
      }
    }
    .buttonStyle(.catbird(model.isSaved ? .tonal : .primary, size: .lg, fullWidth: true))
    .accessibilityAddTraits(model.isSaved ? .isSelected : [])
    .accessibilityLabel(
      model.isSaved
        ? Text("Remove \(detail.community.title) from saved communities")
        : Text("Save \(detail.community.title) privately")
    )
    .accessibilityIdentifier("community.save")
  }

  private func chooser(_ checked: Checked) -> some View {
    Button {
      guard review == nil, accepts(checked.id),
        let latest = reading.checked(for: checked.id), latest.canReview
      else { return }
      review = latest
    } label: {
      if checked.content.feeds.isEmpty {
        Text("People to explore")
      } else if checked.content.people.isEmpty {
        Text("Explore feeds")
      } else {
        Text("Feeds & people")
      }
    }
    .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
    .accessibilityHint("Preview suggestions and review any changes before applying them")
    .accessibilityIdentifier("community.choose")
    .accessibilityFocused($isReviewFocused)
    .onAppear {
      if restoreReviewFocus {
        isReviewFocused = true
        restoreReviewFocus = false
      }
    }
  }

  private func recheckAfterReview() {
    guard model.acceptsExamples(from: epoch) else { return }
    restoreReviewFocus = true
    retryResources()
  }
}
