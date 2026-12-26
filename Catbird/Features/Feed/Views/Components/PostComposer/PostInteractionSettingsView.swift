//
//  PostInteractionSettingsView.swift
//  Catbird
//

import Petrel
import SwiftUI

/// One choice of several: what it is, and a checkmark while it is on.
private struct InteractionChoiceRow: View {
  let title: Text
  let systemImage: String
  let isSelected: Bool
  let action: () -> Void
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.sm) {
        Image(systemName: systemImage)
          .foregroundStyle(theme.text(isEnabled ? .secondary : .disabled))
          .frame(width: Space.x3l)
          .accessibilityHidden(true)
        title
          .foregroundStyle(theme.text(isEnabled ? .primary : .disabled))
        Spacer()
        if isSelected {
          Image(systemName: "checkmark")
            .catbirdSymbol(.compact, weight: .semibold)
            .foregroundStyle(theme.accentChrome)
            .accessibilityHidden(true)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

public struct PostInteractionSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState

  private var externalBinding: Binding<PostInteractionSettingsState>?
  private let post: AppBskyFeedDefs.PostView?
  private let rootPostURI: ATProtocolURI?
  private let isRootAuthor: Bool
  private let isPostPublishMode: Bool
  private let canEditThreadgate: Bool

  @State private var localSettings: PostInteractionSettingsState
  @State private var initialSettings: PostInteractionSettingsState?
  @State private var userLists: [AppBskyGraphDefs.ListView] = []
  @State private var isLoadingLists = false
  @State private var isLoadingRecords = false
  @State private var loadFailed = false
  @State private var isSaving = false
  @State private var errorMessage: String?
  /// Composer mode initializer
  public init(
    settings: Binding<PostInteractionSettingsState>,
    canEditThreadgate: Bool = true
  ) {
    self.externalBinding = settings
    self.post = nil
    self.rootPostURI = nil
    self.isRootAuthor = canEditThreadgate
    self.isPostPublishMode = false
    self.canEditThreadgate = canEditThreadgate

    let initial = settings.wrappedValue
    _localSettings = State(initialValue: initial)
  }

  /// Post-publish editing mode initializer (G12)
  public init(
    post: AppBskyFeedDefs.PostView,
    rootPostURI: ATProtocolURI? = nil,
    isRootAuthor: Bool = true
  ) {
    self.externalBinding = nil
    self.post = post
    self.rootPostURI = rootPostURI
    self.isRootAuthor = isRootAuthor
    self.isPostPublishMode = true
    self.canEditThreadgate = isRootAuthor

    let initial = PostInteractionSettingsState()
    _localSettings = State(initialValue: initial)
  }

  public var body: some View {
    NavigationStack {
      Form {
        if let errorMessage {
          Section {
            CatbirdNotice(
              tone: .error, message: Text(errorMessage),
              actionTitle: loadFailed ? Text("Retry") : nil,
              action: loadFailed ? { Task { await loadExistingRecords() } } : nil
            )
            .catbirdNoticeRow()
          }
        }
        // Section 1: Who can reply
        Section {
          soleOptionRow(.everybody)
          soleOptionRow(.nobody)
        } header: {
          Text("Who can reply")
        } footer: {
          if !canEditThreadgate {
            Text("Only the thread author can adjust who can reply.")
          }
        }

        // Combined options
        if canEditThreadgate {
          Section {
            ForEach(
              ThreadgateSettings.ReplyOption.allCases.filter {
                $0 != .everybody && $0 != .nobody
              }
            ) { option in
              InteractionChoiceRow(
                title: Text(option.localizedTitle), systemImage: option.iconName,
                isSelected: localSettings.threadgate.enabledOptions.contains(option)
              ) {
                toggleOption(option)
              }
              .disabled(loadFailed || isLoadingRecords)
            }
          } header: {
            Text("Or combine these options")
          }

          // Custom lists
          if !userLists.isEmpty || isLoadingLists {
            Section {
              if isLoadingLists {
                HStack {
                  Spacer()
                  ProgressView()
                  Spacer()
                }
              } else {
                ForEach(userLists, id: \.uri) { list in
                  InteractionChoiceRow(
                    title: Text(list.name), systemImage: "list.bullet",
                    isSelected: localSettings.threadgate.selectedLists.contains(list.uri.uriString())
                  ) {
                    toggleList(list)
                  }
                  .disabled(loadFailed || isLoadingRecords)
                }
              }
            } header: {
              Text("User lists")
            }
          }
        }
        // Section 2: Quote posts
        Section {
          Toggle("Allow quote posts", isOn: $localSettings.allowQuotes)
            .onChange(of: localSettings.allowQuotes) { _, _ in
              syncExternalSettings()
            }
            .disabled(loadFailed || isLoadingRecords)
        } header: {
          Text("Quote posts")
        } footer: {
          Text("If turned off, other people won’t be able to quote this post.")
        }
      }
      .navigationTitle("Interaction Settings")
      .platformInlineNavigationTitle()
      .toolbar {
        if isPostPublishMode {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
              dismiss()
            }
            .disabled(isSaving)
          }

          ToolbarItem(placement: .confirmationAction) {
            if isSaving {
              ProgressView()
            } else {
              Button {
                Task {
                  await savePostPublishSettings()
                }
              } label: {
                Text("Save", comment: "Button to save post interaction settings")
              }
              .disabled(isLoadingRecords || loadFailed)
            }
          }
        } else {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
              dismiss()
            }
          }
        }
      }
      .task {
        if isPostPublishMode {
          await loadExistingRecords()
        }
        if canEditThreadgate {
          await loadUserLists()
        }
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  /// "Anyone" or "Nobody": the choices that rule out every other one.
  private func soleOptionRow(_ option: ThreadgateSettings.ReplyOption) -> some View {
    InteractionChoiceRow(
      title: Text(option.localizedTitle), systemImage: option.iconName,
      isSelected: localSettings.threadgate.primaryOption == option
        && localSettings.threadgate.enabledOptions.isEmpty
    ) {
      localSettings.threadgate.selectOption(option)
      syncExternalSettings()
    }
    .disabled(!canEditThreadgate || loadFailed || isLoadingRecords)
  }

  private func syncExternalSettings() {
    externalBinding?.wrappedValue = localSettings
  }

  private func toggleOption(_ option: ThreadgateSettings.ReplyOption) {
    localSettings.threadgate.toggleOption(option)
    syncExternalSettings()
  }

  private func toggleList(_ list: AppBskyGraphDefs.ListView) {
    let listURI = list.uri.uriString()
    localSettings.threadgate.toggleList(listURI)
    syncExternalSettings()
  }

  private func loadUserLists() async {
    guard let client = appState.atProtoClient else { return }

    isLoadingLists = true
    defer { isLoadingLists = false }

    do {
      let did = appState.userDID
      let params = AppBskyGraphGetLists.Parameters(
        actor: try ATIdentifier(string: did),
        limit: 50,
        cursor: nil
      )

      let (code, output) = try await client.app.bsky.graph.getLists(input: params)
      if code == 200, let output = output {
        userLists = output.lists
      }
    } catch {
      // User lists loading failed, degrade gracefully
    }
  }

  private func isRecordNotFoundError(_ error: Error) -> Bool {
    if let protoError = error as? ATProtoError<ComAtprotoRepoGetRecord.Error>, protoError.error == .recordNotFound {
      return true
    }
    if let directError = error as? ComAtprotoRepoGetRecord.Error, directError == .recordNotFound {
      return true
    }
    if let xrpcError = error as? ATProtoXRPCError, xrpcError.error == "RecordNotFound" {
      return true
    }
    return false
  }

  private func loadExistingRecords() async {
    guard let client = appState.atProtoClient, let post = post else { return }
    isLoadingRecords = true
    loadFailed = false
    errorMessage = nil
    defer { isLoadingRecords = false }

    let did = appState.userDID
    let targetRootURI = rootPostURI ?? post.uri
    var existingTg: AppBskyFeedThreadgate?
    var existingPg: AppBskyFeedPostgate?

    // 1. Fetch threadgate if root author
    if isRootAuthor, let rootRkey = targetRootURI.recordKey {
      do {
        let params = ComAtprotoRepoGetRecord.Parameters(
          repo: try ATIdentifier(string: did),
          collection: AppBskyFeedThreadgate.typeNSID,
          rkey: try RecordKey(keyString: rootRkey)
        )
        let (code, output) = try await client.com.atproto.repo.getRecord(input: params)
        if (200...299).contains(code) {
          if let record = output {
            existingTg = record.value.decoded(AppBskyFeedThreadgate.self)
          }
        } else {
          throw PostManager.AuthError.badResponse(code)
        }
      } catch {
        if isRecordNotFoundError(error) {
          existingTg = nil
        } else {
          loadFailed = true
          errorMessage = String(localized: "Couldn’t load reply settings. Try again.", comment: "Error when loading post reply and quote settings fails")
          return
        }
      }
    }

    // 2. Fetch postgate for post
    if let postRkey = post.uri.recordKey {
      do {
        let params = ComAtprotoRepoGetRecord.Parameters(
          repo: try ATIdentifier(string: did),
          collection: AppBskyFeedPostgate.typeNSID,
          rkey: try RecordKey(keyString: postRkey)
        )
        let (code, output) = try await client.com.atproto.repo.getRecord(input: params)
        if (200...299).contains(code) {
          if let record = output {
            existingPg = record.value.decoded(AppBskyFeedPostgate.self)
          }
        } else {
          throw PostManager.AuthError.badResponse(code)
        }
      } catch {
        if isRecordNotFoundError(error) {
          existingPg = nil
        } else {
          loadFailed = true
          errorMessage = String(localized: "Couldn’t load reply settings. Try again.", comment: "Error when loading post reply and quote settings fails")
          return
        }
      }
    }

    let loadedSettings = PostInteractionSettingsState(
      threadgateRecord: existingTg,
      postgateRecord: existingPg
    )
    initialSettings = loadedSettings
    localSettings = loadedSettings
  }

  private func savePostPublishSettings() async {
    guard let post = post else { return }
    isSaving = true
    errorMessage = nil

    if let initial = initialSettings, initial == localSettings {
      dismiss()
      return
    }

    do {
      let targetRootURI = rootPostURI ?? post.uri
      try await appState.postManager.updateInteractionSettings(
        postURI: post.uri,
        rootPostURI: targetRootURI,
        settings: localSettings
      )

      await MainActor.run {
        appState.toastManager.show(
          ToastItem(
            message: String(localized: "Interaction settings updated", comment: "Toast shown when post reply and quote settings are saved"),
            icon: "checkmark.circle.fill",
            duration: 2.5
          )
        )
        NotificationCenter.default.post(name: .threadUpdated, object: nil)
        NotificationCenter.default.post(name: .feedUpdated, object: nil)
        dismiss()
      }
    } catch {
      errorMessage = String(localized: "Couldn’t update reply settings. Try again.", comment: "Error when saving post reply and quote settings fails")
      isSaving = false
    }
  }

}
