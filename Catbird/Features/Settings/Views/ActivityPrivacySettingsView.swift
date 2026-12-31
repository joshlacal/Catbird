import SwiftUI
import Petrel

public enum ActivityPrivacyOption: String, CaseIterable, Identifiable {
  case followers = "followers"
  case mutuals = "mutuals"
  case none = "none"

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .followers: String(localized: "Anyone Who Follows Me", comment: "Post activity subscription privacy option.")
    case .mutuals: String(localized: "Only Followers Who I Follow", comment: "Post activity subscription privacy option.")
    case .none: String(localized: "No One", comment: "Post activity subscription privacy option.")
    }
  }

  public var subtitle: String {
    switch self {
    case .followers: String(localized: "Anyone who follows you can choose to get alerts when you post.", comment: "Post activity subscription option description.")
    case .mutuals: String(localized: "Only people who follow you and whom you follow back can choose to get alerts when you post.", comment: "Post activity subscription option description.")
    case .none: String(localized: "No one can choose to get alerts when you post.", comment: "Post activity subscription option description.")
    }
  }
}

private struct ActivityPrivacySettingsRecord {
  var allowSubscriptions: String
  var cid: CIDString?
}

struct ActivityPrivacySettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.settingsDraftGuard) private var settingsDraftGuard
  let initialFocus: SettingsControlID?
  @State private var editor: AccountSettingsEditSession<ActivityPrivacySettingsRecord>?

  init(initialFocus: SettingsControlID? = nil) {
    self.initialFocus = initialFocus
  }

  private var requestedFocus: SettingsControlID? {
    guard let initialFocus else { return nil }
    switch editor?.state {
    case .loadFailed: return .init(rawValue: "privacy.activityRetryLoad")
    case .saveFailed: return .init(rawValue: "privacy.activityRetrySave")
    default: return initialFocus
    }
  }

  private var isFocusReady: Bool {
    switch editor?.state {
    case .ready, .loadFailed, .saveFailed: true
    default: false
    }
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: requestedFocus, isReady: isFocusReady) {
      SettingsScopeSection()
      if let editor {
        if editor.state == .unavailable {
          Section { Text("This account is no longer active. Open Settings for the current account.") }
        } else if editor.state == .loading {
          Section { ProgressView("Loading this setting…") }
        } else if editor.state == .loadFailed {
          Section {
            Text("This setting couldn’t be loaded.")
            Text(editor.errorMessage ?? "Try again.")
              .appFont(AppTextRole.footnote).foregroundStyle(.secondary)
            Button("Try Again") { Task { await editor.load() } }
              .settingsControl(.init(rawValue: "privacy.activityRetryLoad"))
          }
          .settingsControl(.init(rawValue: "privacy.activitySubscriptions"))
        } else {
          Section {
            if let value = editor.displayedValue,
               ActivityPrivacyOption(rawValue: value.allowSubscriptions) == nil {
              Text("Your current choice isn’t supported by this version of Catbird. It stays unchanged unless you pick one below.")
                .appFont(AppTextRole.footnote).foregroundStyle(.secondary)
            }
            ForEach(ActivityPrivacyOption.allCases) { option in
              Button { select(option, in: editor) } label: {
                HStack(alignment: .top, spacing: Space.md) {
                  Image(systemName: editor.displayedValue?.allowSubscriptions == option.rawValue
                    ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                  VStack(alignment: .leading, spacing: Space.xs) {
                    Text(option.title).foregroundStyle(.primary)
                    Text(option.subtitle).appFont(AppTextRole.footnote).foregroundStyle(.secondary)
                  }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(!editor.canEdit)
              .accessibilityAddTraits(editor.displayedValue?.allowSubscriptions == option.rawValue ? .isSelected : [])
            }
          } header: {
            Text("Who Can Get Alerts About Your Posts")
          } footer: {
            Text("This only controls who can turn on alerts for your posts. Your posts stay as visible as before.")
          }
          .settingsControl(.init(rawValue: "privacy.activitySubscriptions"))
          if editor.state == .saving {
            Section { ProgressView("Saving…") }
          } else if editor.state == .saveFailed {
            Section {
              Text("This change couldn’t be confirmed. Your last saved choice is shown.")
              Text(editor.errorMessage ?? "Try the change again or reload the saved choice.")
                .appFont(AppTextRole.footnote).foregroundStyle(.secondary)
              Button("Try This Change Again") { editor.retrySave() }
                .settingsControl(.init(rawValue: "privacy.activityRetrySave"))
              Button("Reload Saved Choice") { Task { await editor.load() } }
            }
          }
        }
      } else {
        Section { ProgressView("Loading this setting…") }
      }
      Section("Activity Alerts") {
        if settingsDraftGuard != nil {
          SettingsLink(
            screen: .activitySubscriptions,
            summary: String(
              localized: "Manage accounts you get post alerts from",
              comment: "Summary for Activity Alerts link in privacy settings"
            ),
            systemImage: "bell.badge",
            family: .notifications
          )
        } else {
          NavigationLink {
            ActivitySubscriptionsView()
          } label: {
            SettingsNavigationRow(
              localizedTitle: SettingsScreenID.activitySubscriptions.title,
              summary: String(
                localized: "Manage accounts you get post alerts from",
                comment: "Summary for Activity Alerts link in privacy settings"
              ),
              systemImage: "bell.badge",
              family: .notifications
            )
          }
        }
      }
    }
    .navigationTitle("Who Can Get Alerts About Your Posts")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .task(id: appState.userDID) { await loadEditor() }
    .onDisappear { editor?.invalidate() }
  }

  @MainActor
  private func loadEditor() async {
    editor?.invalidate()
    let account = appState.userDID
    let contextRevision = AppStateManager.shared.settingsAccountContextRevision
    let state = appState
    let client = state.atProtoClient
    let session = AccountSettingsEditSession<ActivityPrivacySettingsRecord>(
      accountDID: account,
      allowEditingAfterSaveFailure: false,
      isCurrentAccount: {
        AppStateManager.shared.lifecycle.userDID == account
          && AppStateManager.shared.settingsAccountContextRevision == contextRevision
          && !state.isTransitioningAccounts
          && state.atProtoClient === client
      },
      load: {
        return try await state.performSettingsAccountOperation {
          guard let client else { throw ActivityPrivacySettingsError.notAuthenticated }
          do {
            let (code, output) = try await client.com.atproto.repo.getRecord(input: .init(
              repo: try ATIdentifier(string: account),
              // app.bsky.notification.declaration
              collection: AppBskyNotificationDeclaration.typeNSID,
              rkey: RecordKey.selfKey
            ))
            guard code == 200, let output,
                  let record = output.value.decoded(AppBskyNotificationDeclaration.self) else {
              throw ActivityPrivacySettingsError.response(code)
            }
            return ActivityPrivacySettingsRecord(allowSubscriptions: record.allowSubscriptions, cid: output.cid)
          } catch ComAtprotoRepoGetRecord.Error.recordNotFound {
            return ActivityPrivacySettingsRecord(allowSubscriptions: ActivityPrivacyOption.followers.rawValue, cid: nil)
          } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error> where error.error == .recordNotFound {
            return ActivityPrivacySettingsRecord(allowSubscriptions: ActivityPrivacyOption.followers.rawValue, cid: nil)
          } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
            return ActivityPrivacySettingsRecord(allowSubscriptions: ActivityPrivacyOption.followers.rawValue, cid: nil)
          }
        }
      },
      save: { value in
        return try await state.performSettingsAccountOperation {
          guard let client, AppStateManager.shared.lifecycle.userDID == account,
                AppStateManager.shared.settingsAccountContextRevision == contextRevision, !state.isTransitioningAccounts,
                state.atProtoClient === client else { throw ActivityPrivacySettingsError.accountChanged }
          let (code, output) = try await client.com.atproto.repo.putRecord(input: .init(
            repo: try ATIdentifier(string: account),
            collection: AppBskyNotificationDeclaration.typeNSID,
            rkey: RecordKey.selfKey,
            record: .record(AppBskyNotificationDeclaration(allowSubscriptions: value.allowSubscriptions)),
            swapRecord: value.cid.map { .value($0) }
          ))
          guard code == 200, let output else { throw ActivityPrivacySettingsError.response(code) }
          return ActivityPrivacySettingsRecord(allowSubscriptions: value.allowSubscriptions, cid: output.cid)
        }
      }
    )
    editor = session
    await session.load()
  }

  @MainActor
  private func select(_ option: ActivityPrivacyOption, in session: AccountSettingsEditSession<ActivityPrivacySettingsRecord>) {
    guard session.canEdit, var value = session.confirmedValue,
          value.allowSubscriptions != option.rawValue else { return }
    value.allowSubscriptions = option.rawValue
    session.submit(value)
  }
}

private enum ActivityPrivacySettingsError: LocalizedError {
  case notAuthenticated, accountChanged, response(Int)

  var errorDescription: String? {
    switch self {
    case .notAuthenticated: String(localized: "Sign in to load this setting.", comment: "Error when loading post subscription settings while signed out.")
    case .accountChanged: String(localized: "The account changed. Open these settings again.", comment: "Error when the active account changed while editing subscription settings.")
    case .response(let code): String(localized: "This setting couldn’t be confirmed (status \(code)). Try again.", comment: "Error when saving post subscription rule returns an HTTP error code.")
    }
  }
}
