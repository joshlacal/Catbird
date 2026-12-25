import Foundation
import OSLog
import Petrel
import SwiftUI

/// Graceful fallback step when Community Intelligence XRPC returns 503 during new-account onboarding,
/// built 100% on Catbird Design System (`Core/UI/Kit/`) tokens and primitives.
public struct OnboardingSuggestedAccountsStep: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let selectedInterests: [String]
  let onContinue: () -> Void
  let onSkip: () -> Void

  @State private var suggestedActors: [AppBskyActorDefs.ProfileView] = []
  @State private var followedDIDs: Set<String> = []
  @State private var followInProgressDIDs: Set<String> = []
  @State private var isLoading: Bool = true
  @State private var errorMessage: String?
  @State private var followAllError: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "OnboardingSuggestedAccounts")

  public init(
    selectedInterests: [String],
    onContinue: @escaping () -> Void,
    onSkip: @escaping () -> Void
  ) {
    self.selectedInterests = selectedInterests
    self.onContinue = onContinue
    self.onSkip = onSkip
  }

  public var body: some View {
    VStack(spacing: 0) {
      headerSection
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.md)
        .padding(.bottom, Space.sm)

      if isLoading {
        VStack(spacing: Space.md) {
          Spacer()
          BirdSpinner(mood: .thinking)
          Text("Finding accounts for you…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
          Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let error = errorMessage {
        VStack(spacing: Space.md) {
          Spacer()
          CatbirdNotice(
            tone: .warning,
            title: Text("Suggestions Unavailable"),
            message: Text(error),
            actionTitle: Text("Try Again"),
            action: { Task { await loadSuggestedAccounts() } }
          )
          .padding(.horizontal, Space.screenMargin)
          Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if suggestedActors.isEmpty {
        VStack(spacing: Space.md) {
          Spacer()
          CatbirdNotice(
            tone: .info,
            title: Text("No Suggestions Right Now"),
            message: Text("You can discover feeds and creators anytime in Search.")
          )
          .padding(.horizontal, Space.screenMargin)
          Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        if let followAllError {
          CatbirdNotice(
            tone: .warning,
            message: Text(followAllError),
            actionTitle: Text("Dismiss"),
            action: { self.followAllError = nil }
          )
          .padding(.horizontal, Space.screenMargin)
          .padding(.bottom, Space.sm)
        }

        SettingsList {
          SuggestedStarterPacksSection(interests: selectedInterests.compactMap(BlueskyInterests.normalizedID))
          Section {
            ForEach(suggestedActors, id: \.did) { actor in
              suggestedActorRow(actor)
            }
          } header: {
            HStack(spacing: Space.sm) {
              Text("\(suggestedActors.count) Suggested", comment: "Section header count of suggested accounts to follow in onboarding.")
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(theme.text(.secondary))
              Spacer()
              Button {
                followAll()
              } label: {
                Text("Follow All", comment: "Button action to follow all suggested accounts in onboarding.")
              }
              .buttonStyle(.catbird(.quiet, size: .sm))
            }
          }
        }
        .modifier(SuggestedAccountsListStyle())
      }
    }
    .safeAreaInset(edge: .bottom) {
      bottomActionDock
    }
    .task {
      await loadSuggestedAccounts()
    }
  }

  private var headerSection: some View {
    VStack(spacing: Space.xs) {
      Text("Suggested Accounts (Optional)")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Accounts matching your selected topics. Only accounts you choose will be followed.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
    }
  }

  private var bottomActionDock: some View {
    VStack(spacing: Space.sm) {
      Button(action: onContinue) {
        if followedDIDs.isEmpty {
          Text("Launch Catbird", comment: "Button to finish onboarding from fallback suggested accounts.")
        } else {
          Text("Follow \(followedDIDs.count) & Launch", comment: "Button to finish onboarding showing followed account count.")
        }
      }
      .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true))

      Button("Skip for Now", action: onSkip)
        .buttonStyle(.catbird(.quiet, size: .sm))
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  private func suggestedActorRow(_ actor: AppBskyActorDefs.ProfileView) -> some View {
    let did = actor.did.didString()
    let isFollowing = followedDIDs.contains(did)
    let isProcessing = followInProgressDIDs.contains(did)
    let avatarURL = actor.avatar.flatMap { URL(string: $0.uriString()) }

    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: avatarURL,
        displayName: actor.displayName,
        handle: actor.handle.value,
        size: AvatarSize.md,
        did: did,
        labels: actor.labels
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        if let displayName = actor.displayName, !displayName.isEmpty {
          Text(displayName)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
        }
        Text(verbatim: "@\(actor.handle.value)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        if let description = actor.description, !description.isEmpty {
          Text(description)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(2)
            .padding(.top, Space.hairline)
        }
      }

      Spacer(minLength: Space.sm)

      FollowButton(
        state: isFollowing ? .following : .notFollowing,
        isLoading: isProcessing,
        size: .compact,
        action: { toggleFollow(for: actor) }
      )
      .allowsHitTesting(!(isProcessing || isFollowing))
    }
    .padding(.vertical, Space.xs)
  }

  // MARK: - Network Methods

  private func loadSuggestedAccounts() async {
    let signpost = PerformanceSignposts.beginInterval("OnboardingSuggestedReady")
    defer { PerformanceSignposts.endInterval("OnboardingSuggestedReady", signpost) }

    guard let client = appState.atProtoClient else {
      isLoading = false
      errorMessage = String(
        localized: "Suggestions aren’t available right now.",
        comment: "Error message when onboarding suggested accounts cannot be fetched because client is unavailable."
      )
      return
    }

    isLoading = true
    errorMessage = nil

    let viewer = appState.userDID
    let interestIDs = selectedInterests.compactMap(BlueskyInterests.normalizedID)
    let sortedInterestIDs = interestIDs.sorted()
    var categories: [String?] = sortedInterestIDs.isEmpty ? [nil] : sortedInterestIDs.map { Optional($0) }
    if !sortedInterestIDs.isEmpty {
      categories.append(nil)
    }

    typealias CategoryResult = (index: Int, actors: [AppBskyActorDefs.ProfileView])

    let results: [CategoryResult] = await withTaskGroup(of: CategoryResult?.self) { group in
      for (index, category) in categories.enumerated() {
        group.addTask {
          let limit = (category == nil) ? 30 : 25
          let params = AppBskyUnspeccedGetSuggestedOnboardingUsers.Parameters(
            category: category,
            limit: limit
          )
          do {
            let (code, output) = try await BlueskyTopicsHeader.perform(interests: interestIDs) {
              try await client.app.bsky.unspecced.getSuggestedOnboardingUsers(input: params)
            }
            if code == 200, let data = output {
              return (index: index, actors: data.actors)
            }
          } catch {}
          return nil
        }
      }

      var collected: [CategoryResult] = []
      for await result in group {
        if let result {
          collected.append(result)
        }
      }
      return collected.sorted { $0.index < $1.index }
    }

    guard !Task.isCancelled, appState.userDID == viewer,
      !appState.isAccountSwitchSuspended, appState.atProtoClient === client
    else { return }
    var actors: [AppBskyActorDefs.ProfileView] = []
    var seenDIDs = Set<String>()
    var initialFollowed = Set<String>()

    for result in results where result.index < (sortedInterestIDs.isEmpty ? 1 : sortedInterestIDs.count) {
      for actor in DiscoverySuggestions.visiblePeople(
        result.actors, account: viewer, policy: appState.moderationPolicy
      ) {
        let did = actor.did.didString()
        if seenDIDs.insert(did).inserted {
          actors.append(actor)
          if actor.viewer?.following != nil {
            initialFollowed.insert(did)
          }
        }
      }
    }

    if actors.count < 5, let globalResult = results.first(where: { $0.index == categories.count - 1 }) {
      for actor in DiscoverySuggestions.visiblePeople(
        globalResult.actors, account: viewer, policy: appState.moderationPolicy
      ) {
        let did = actor.did.didString()
        if seenDIDs.insert(did).inserted {
          actors.append(actor)
          if actor.viewer?.following != nil {
            initialFollowed.insert(did)
          }
        }
      }
    }

    if actors.isEmpty {
      self.errorMessage = String(
        localized: "Couldn’t load suggested accounts. Try again.",
        comment: "Error message when onboarding suggested accounts list fails to load."
      )
      self.isLoading = false
    } else {
      self.suggestedActors = actors
      self.followedDIDs.formUnion(initialFollowed)
      self.isLoading = false
    }
  }

  private func toggleFollow(for actor: AppBskyActorDefs.ProfileView) {
    let did = actor.did.didString()
    guard !followedDIDs.contains(did) else { return }

    followInProgressDIDs.insert(did)
    followedDIDs.insert(did)

    Task {
      do {
        let success = try await appState.follow(did: did)
        await MainActor.run {
          followInProgressDIDs.remove(did)
          if !success {
            followedDIDs.remove(did)
          }
        }
      } catch {
        await MainActor.run {
          followInProgressDIDs.remove(did)
          followedDIDs.remove(did)
          logger.error("Failed to follow user \(did): \(error)")
        }
      }
    }
  }

  private func followAll() {
    let actorsToFollow = suggestedActors.filter { !followedDIDs.contains($0.did.didString()) }
    guard !actorsToFollow.isEmpty else { return }

    followAllError = nil
    guard let client = appState.atProtoClient else {
      followAllError = String(
        localized: "Couldn’t follow accounts. Please try again.",
        comment: "Error banner when bulk-following suggested accounts cannot start."
      )
      return
    }

    let toFollowDIDs = actorsToFollow.map { $0.did.didString() }
    let toFollowSet = Set(toFollowDIDs)
    followInProgressDIDs.formUnion(toFollowSet)
    followedDIDs.formUnion(toFollowSet)

    Task { @MainActor in
      let signpost = PerformanceSignposts.beginInterval("FollowAllDone")
      defer { PerformanceSignposts.endInterval("FollowAllDone", signpost) }

      let chunkSize = 50
      let chunks = stride(from: 0, to: actorsToFollow.count, by: chunkSize).map {
        Array(actorsToFollow[$0..<min($0 + chunkSize, actorsToFollow.count)])
      }

      for (chunkIndex, chunk) in chunks.enumerated() {
        let chunkDIDs = chunk.map { $0.did.didString() }
        do {
          let subjectDIDs = chunk.compactMap { try? DID(didString: $0.did.didString()) }
          let creates = try StarterPackService.shared.buildFollowWrites(subjectDIDs: subjectDIDs, via: nil)
          let writes = creates.map { ComAtprotoRepoApplyWrites.InputWritesUnion($0) }

          let input = try ComAtprotoRepoApplyWrites.Input(
            repo: ATIdentifier(string: appState.userDID),
            validate: true,
            writes: writes
          )

          let (responseCode, _) = try await client.com.atproto.repo.applyWrites(input: input)
          guard responseCode == 200 else {
            throw NSError(
              domain: "OnboardingSuggestedAccounts",
              code: responseCode,
              userInfo: [NSLocalizedDescriptionKey: "applyWrites failed with code \(responseCode)"]
            )
          }

          followInProgressDIDs.subtract(chunkDIDs)
        } catch {
          logger.error("Failed batch follow at chunk \(chunkIndex): \(error.localizedDescription)")
          for remainingChunk in chunks[chunkIndex...] {
            let remainingDIDs = remainingChunk.map { $0.did.didString() }
            followInProgressDIDs.subtract(remainingDIDs)
            followedDIDs.subtract(remainingDIDs)
          }
          followAllError = String(
            localized: "Couldn’t follow everyone. Try again.",
            comment: "Error banner when bulk-following suggested accounts partially fails."
          )
          break
        }
      }

      appState.graphManager.invalidateCache(for: .relationshipChanged, cacheTypes: .following)
    }
  }
}

private struct SuggestedAccountsListStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.listStyle(.insetGrouped)
    #else
    content.listStyle(.inset)
    #endif
  }
}
