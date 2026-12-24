import Petrel
import PetrelOzone
import SwiftUI

/// Composite task identity for moderation inbox views so SwiftUI cancels stale requests on
/// account switch, client replacement, or model reset.
struct ModerationInboxTaskID: Hashable {
  let userDID: String
  let generation: Int
  let modelID: ObjectIdentifier?
}

private struct ModerationInboxSectionTaskID: Hashable {
  let taskID: ModerationInboxTaskID
  let section: ModerationInboxModel.Section
}

/// The Moderation Inbox: what happened to the account, what it can do about it, and the reports it has sent.
struct ModerationInboxView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var showsNotificationSettings = false

  init() {}

  var body: some View {
    let model = appState.moderationInboxModel
    let taskID = ModerationInboxTaskID(
      userDID: appState.userDID,
      generation: appState.moderationInboxGeneration,
      modelID: model.map(ObjectIdentifier.init))
    Group {
      if let model {
        content(model, taskID: taskID)
      } else {
        ModerationInboxMessage(
          systemImage: "person.crop.circle.badge.exclamationmark",
          title: String(localized: "Sign in to see your inbox", comment: "Moderation inbox"),
          message: String(
            localized: "The Moderation Inbox is available once you are signed in.",
            comment: "Moderation inbox"))
      }
    }
    .navigationTitle(Text("Moderation Inbox", comment: "Moderation inbox screen title"))
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    .background(theme.surface(.grouped))
    .task(id: taskID) {
      await model?.refresh()
    }
  }

  @ViewBuilder
  private func content(_ model: ModerationInboxModel, taskID: ModerationInboxTaskID) -> some View {
    switch model.availability {
    case .notAvailable:
      ModerationInboxMessage(
        systemImage: "tray",
        title: String(localized: "Not available yet", comment: "Moderation inbox"),
        message: String(
          localized:
            "The Moderation Inbox is not available for your account yet. When it is, reports, actions and appeals will show up here.",
          comment: "Moderation inbox"))
    case .failed where !model.activity.hasLoaded:
      ErrorStateView(
        message: model.availabilityMessage ?? "",
        title: String(localized: "Couldn’t Load Your Inbox", comment: "Moderation inbox"),
        systemImage: "wifi.exclamationmark",
        style: .overlay,
        retryAction: { Task { await model.refresh() } })
    case .unknown:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    default:
      list(model, taskID: taskID)
    }
  }

  private func list(_ model: ModerationInboxModel, taskID: ModerationInboxTaskID) -> some View {
    @Bindable var model = model
    return List {
      if let standing = model.standing, standing.needsNotice {
        Section { ModerationStandingNotice(standing: standing) }
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      Section {
        Picker(selection: $model.selectedSection) {
          ForEach(ModerationInboxModel.Section.allCases) { section in
            Text(section.title).tag(section)
          }
        } label: {
          Text("Inbox section", comment: "Moderation inbox picker label")
        }
        .pickerStyle(.segmented)
      }
      .listRowBackground(Color.clear)
      switch model.selectedSection {
      case .activity: activityRows(model)
      case .actionsOnYou: actionRows(model)
      case .yourReports: reportRows(model)
      }
    }
    .refreshable { await model.refresh() }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        NavigationLink {
          ModerationInboxNotificationSettingsView()
        } label: {
          Image(systemName: "bell.badge")
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        }
        .accessibilityLabel(Text("Inbox notifications", comment: "Moderation inbox toolbar"))
      }
    }
    .task(id: ModerationInboxSectionTaskID(taskID: taskID, section: model.selectedSection)) {
      await model.loadIfNeeded(model.selectedSection)
      await model.markSeen(model.selectedSection)
    }
  }

  // MARK: - Tabs

  @ViewBuilder
  private func activityRows(_ model: ModerationInboxModel) -> some View {
    let state = model.activity
    if let error = state.errorMessage, state.items.isEmpty {
      ModerationInboxListError(message: error) { Task { await model.refreshList(.activity) } }
    } else if state.hasLoaded && state.items.isEmpty {
      ModerationInboxEmpty(
        message: String(
          localized: "Nothing yet. Reports you send and actions on your account will appear here.",
          comment: "Moderation inbox empty"))
    } else if !state.hasLoaded {
      ModerationInboxLoadingRow()
    } else {
      Section {
        ForEach(state.items, id: \.inboxKey) { item in
          ModerationNotificationRow(notification: item, model: model)
            .onAppear { loadMoreIfLast(item.inboxKey, in: state.items.map(\.inboxKey), model: model, section: .activity) }
        }
        ModerationInboxFooter(state: state.errorMessage, isLoading: state.isLoadingMore)
      }
    }
  }

  @ViewBuilder
  private func actionRows(_ model: ModerationInboxModel) -> some View {
    let state = model.actions
    if let error = state.errorMessage, state.items.isEmpty {
      ModerationInboxListError(message: error) { Task { await model.refreshList(.actionsOnYou) } }
    } else if state.hasLoaded && state.items.isEmpty {
      ModerationInboxEmpty(
        message: String(
          localized: "No actions have been taken on your account or posts.", comment: "Moderation inbox empty"))
    } else if !state.hasLoaded {
      ModerationInboxLoadingRow()
    } else {
      Section {
        ForEach(state.items, id: \.inboxKey) { item in
          NavigationLink {
            ModerationActionDetailView(subject: ModerationSubjectRef(item.subject), model: model)
          } label: {
            ModerationActionRow(view: item)
          }
          .onAppear { loadMoreIfLast(item.inboxKey, in: state.items.map(\.inboxKey), model: model, section: .actionsOnYou) }
        }
        ModerationInboxFooter(state: state.errorMessage, isLoading: state.isLoadingMore)
      }
    }
  }

  @ViewBuilder
  private func reportRows(_ model: ModerationInboxModel) -> some View {
    let state = model.reports
    if let error = state.errorMessage, state.items.isEmpty {
      ModerationInboxListError(message: error) { Task { await model.refreshList(.yourReports) } }
    } else if state.hasLoaded && state.items.isEmpty {
      ModerationInboxEmpty(
        message: String(localized: "You have not sent any reports.", comment: "Moderation inbox empty"))
    } else if !state.hasLoaded {
      ModerationInboxLoadingRow()
    } else {
      Section {
        ForEach(state.items, id: \.inboxKey) { item in
          NavigationLink {
            ModerationReportDetailView(reportID: item.id, model: model)
          } label: {
            ModerationReportRow(report: item)
          }
          .onAppear { loadMoreIfLast(item.inboxKey, in: state.items.map(\.inboxKey), model: model, section: .yourReports) }
        }
        ModerationInboxFooter(state: state.errorMessage, isLoading: state.isLoadingMore)
      }
    }
  }

  private func loadMoreIfLast(
    _ key: String, in keys: [String], model: ModerationInboxModel, section: ModerationInboxModel.Section
  ) {
    guard key == keys.last else { return }
    Task { await model.loadMore(section) }
  }
}

// MARK: - Entry row and badge

/// The row that opens the inbox from Settings.
struct ModerationInboxEntryRow: View {
  @Environment(AppState.self) private var appState

  init() {}

  var body: some View {
    let model = appState.moderationInboxModel
    let taskID = ModerationInboxTaskID(
      userDID: appState.userDID,
      generation: appState.moderationInboxGeneration,
      modelID: model.map(ObjectIdentifier.init))
    NavigationLink(value: SettingsTarget(screen: .moderationInbox)) {
      HStack(spacing: Space.sm) {
        SettingsNavigationRow(
          title: "Moderation Inbox",
          summary: summary(for: model),
          systemImage: "tray.full",
          family: .moderation)
        if let model, model.availability == .available, model.unreadTotal > 0 {
          CatbirdBadge(LocalizedStringKey("\(model.unreadTotal)"), tone: .accent)
            .accessibilityLabel(Text("\(model.unreadTotal) unread", comment: "Moderation inbox unread count"))
        }
      }
    }
    .task(id: taskID) {
      await model?.refreshSummary()
    }
  }

  private func summary(for model: ModerationInboxModel?) -> String {
    if model?.availability == .notAvailable { return ModerationInboxCopy.notAvailableSummary() }
    return String(
      localized: "Reports, actions on your account, and appeals", comment: "Moderation inbox settings summary")
  }
}

/// A small unread-count badge for the Settings home row. Shows nothing at zero or when unavailable.
struct ModerationInboxUnreadBadge: View {
  @Environment(AppState.self) private var appState

  init() {}

  var body: some View {
    let model = appState.moderationInboxModel
    let taskID = ModerationInboxTaskID(
      userDID: appState.userDID,
      generation: appState.moderationInboxGeneration,
      modelID: model.map(ObjectIdentifier.init))
    Group {
      if let model, model.availability == .available, model.unreadTotal > 0 {
        CatbirdBadge(LocalizedStringKey("\(model.unreadTotal)"), tone: .accent)
          .accessibilityLabel(Text("\(model.unreadTotal) unread", comment: "Moderation inbox unread count"))
      }
    }
    .task(id: taskID) {
      await model?.refreshSummary()
    }
  }
}
