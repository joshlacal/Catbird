//
//  ComposeWidget.swift
//  CatbirdFeedWidget
//

#if os(iOS)
import CatbirdShared
import CatbirdSharedIntents
import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Compose Widget Intent

struct ComposeWidgetIntent: WidgetConfigurationIntent {
  static var title: LocalizedStringResource {
    LocalizedStringResource(
      "Compose Widget",
      comment: "Title for the Quick Compose widget configuration intent."
    )
  }
  static var description: IntentDescription {
    IntentDescription(
      LocalizedStringResource(
        "Quick compose a new post.",
        comment: "Description for the Quick Compose widget configuration intent."
      )
    )
  }

  @Parameter(
    title: LocalizedStringResource(
      "Account",
      comment: "Widget configuration parameter for selecting which Bluesky account composes the post."
    ),
    description: LocalizedStringResource(
      "Which account to compose from",
      comment: "Description for the Account parameter of the Quick Compose widget."
    )
  )
  var account: AccountEntity?

  static var parameterSummary: some ParameterSummary {
    Summary("Compose from \(\.$account)")
  }
}

// MARK: - Compose Entry

struct ComposeWidgetEntry: TimelineEntry {
  let date: Date
    let handoff: ComposeWidgetHandoff?
}

// MARK: - Compose Provider

struct ComposeWidgetProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> ComposeWidgetEntry {
      ComposeWidgetEntry(date: Date(), handoff: nil)
  }

  func snapshot(for configuration: ComposeWidgetIntent, in context: Context) async -> ComposeWidgetEntry {
    resolveEntry(for: configuration)
  }

  func timeline(for configuration: ComposeWidgetIntent, in context: Context) async -> Timeline<ComposeWidgetEntry> {
    let entry = resolveEntry(for: configuration)
      let nextRefresh = Date().addingTimeInterval(WidgetHandoffStore.refreshInterval)
      return Timeline(entries: [entry], policy: .after(nextRefresh))
  }

  private func resolveEntry(for configuration: ComposeWidgetIntent) -> ComposeWidgetEntry {
      ComposeWidgetEntry(
        date: Date(),
        handoff: ComposeWidgetHandoff.resolve(
          configuredAccountID: configuration.account?.id,
          accounts: WidgetDataReader.allAccounts(),
          activeAccountDID: WidgetDataReader.activeAccountDID(),
          isAppLockEnabled: WidgetDataReader.isAppLockEnabled()
      )
      )
  }
}

// MARK: - Compose Widget View

struct ComposeWidgetView: View {
  let entry: ComposeWidgetEntry

  private var promptText: LocalizedStringResource {
      if entry.handoff?.isSignedIn != true {
      return LocalizedStringResource(
        "Open Catbird to sign in",
        comment: "Prompt in the Quick Compose widget when no Bluesky account is signed in."
      )
    }
    return LocalizedStringResource(
      "What’s on your mind?",
      comment: "Compose prompt in the Quick Compose home-screen widget."
    )
  }

  var body: some View {
    VStack(spacing: WidgetSpacing.sm) {
        WidgetAvatar(name: entry.handoff?.displayName ?? entry.handoff?.handle, size: WidgetAvatarSize.xxl)

      Text(promptText)
        .widgetFont(.body, weight: .medium)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)

      Image(systemName: WidgetSymbol.compose)
        .widgetFont(.iconCompact, weight: .medium)
        .foregroundStyle(Color.accentColor)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .containerBackground(.clear, for: .widget)
      .widgetURL(entry.handoff?.url)
  }
}

// MARK: - Compose Widget

struct ComposeWidget: Widget {
  let kind = "CatbirdComposeWidget"

  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: kind,
      intent: ComposeWidgetIntent.self,
      provider: ComposeWidgetProvider()
    ) { entry in
      ComposeWidgetView(entry: entry)
    }
    .configurationDisplayName(
      LocalizedStringResource(
        "Quick Compose",
        comment: "Widget gallery display name for the Quick Compose widget."
      )
    )
    .description(
      LocalizedStringResource(
        "Quickly compose a new post on Bluesky.",
        comment: "Widget gallery description for the Quick Compose widget."
      )
    )
    .supportedFamilies([.systemSmall])
  }
}
#endif
