//
//  ContentLabelView.swift
//  Catbird
//
//  Created by Claude on 5/12/25.
//

import SwiftUI
import Petrel
import Observation

enum PostRevealMotion {
    static func isLayoutAnimationEnabled(reduceMotion: Bool, voiceOverEnabled: Bool) -> Bool {
        !reduceMotion && !voiceOverEnabled
    }

    static func layoutAnimation(reduceMotion: Bool, voiceOverEnabled: Bool) -> Animation? {
        guard isLayoutAnimationEnabled(reduceMotion: reduceMotion, voiceOverEnabled: voiceOverEnabled) else {
            return nil
        }
        return .easeInOut(duration: 0.22)
    }
}

/// Visibility settings for different content categories
enum ContentVisibility: String, Codable, Identifiable, CaseIterable {
    case show = "ignore"  // AT Protocol uses "ignore" for showing content
    case warn = "warn"
    case hide = "hide"

    var id: String { rawValue }

    /// Initialize from AT Protocol preference value
    init(fromPreference value: String) {
        switch value.lowercased() {
        case "ignore":
            self = .show
        case "warn":
            self = .warn
        case "hide":
            self = .hide
        default:
            self = .warn  // Default to warn for unknown values
        }
    }
}

/// Builtin label identifiers the trending topic preview treats as content
/// warnings. Post rendering and the settings screens use `ModerationPolicy`
/// and `ModerationPrefs` instead.
struct ContentLabels {
     static let adultContentLabels: Set<String> = ["nsfw", "porn", "sexual"]
     static let warningContentLabels: Set<String> = ["nudity", "gore", "violence", "graphic", "graphic-media", "corpse", "self-harm", "suggestive"]
     static let contentWarningLabels: Set<String> = adultContentLabels.union(warningContentLabels)
}

/// One compact, tappable row naming the alert and inform causes of a decision
/// (`PostAlerts` upstream). The causes a gate already shows are not passed in,
/// so a post never carries two warnings for the same label.
struct ContentLabelView: View {
    let causes: [ModerationCause]
    @State private var selectedCause: SelectedCausePresentation?

    private struct SelectedCausePresentation: Identifiable {
        let cause: ModerationCause
        var id: ModerationCauseKey { cause.key }
    }

    private var chipItems: [(title: String, cause: ModerationCause)] {
        var seen = Set<String>()
        return causes.compactMap { cause in
            let title = ModerationPresentation.title(for: cause)
            guard seen.insert(title).inserted else { return nil }
            return (title, cause)
        }
    }

    private func chipTone(for cause: ModerationCause) -> CatbirdTone {
        if cause.definition.severity == .alert {
            return .warning
        }
        return .neutral
    }

    private func chipSystemImage(for cause: ModerationCause, index: Int) -> String? {
        if cause.definition.severity == .alert {
            return "exclamationmark.triangle.fill"
        }
        return index == 0 ? "tag" : nil
    }

    var body: some View {
        if !causes.isEmpty {
            let items = chipItems
            LabelChipFlowLayout {
                ForEach(Array(items.enumerated()), id: \.element.cause.key) { index, item in
                    LabelChip(
                        title: item.title,
                        systemImage: chipSystemImage(for: item.cause, index: index),
                        tone: chipTone(for: item.cause)
                    ) {
                        selectedCause = SelectedCausePresentation(cause: item.cause)
                    }
                    .accessibilityLabel(
                        Text(
                            "Post label: \(item.title)",
                            comment: "Accessibility label for one moderation label chip on a post — variable is the label name"
                        )
                    )
                    .accessibilityHint("Shows label description and who applied it")
                    .accessibilityIdentifier("postLabelChip.\(item.cause.label.val)")
                }
            }
            .padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("postLabelSummary")
            .sheet(item: $selectedCause) { presentation in
                ModerationCauseDetailsView(causes: causes, focusedCauseKey: presentation.cause.key)
            }
        }
    }
}

/// Name, description and issuer of each cause. Labeler display names are
/// looked up only while the sheet is open.
struct ModerationCauseDetailsView: View {
    let causes: [ModerationCause]
    var focusedCauseKey: ModerationCauseKey? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var services: ContentLabelDefinitionLookup.Services = [:]
    @State private var accountDID = ""

    private var orderedCauses: [ModerationCause] {
        guard let focusedCauseKey else { return causes }
        let focused = causes.filter { $0.key == focusedCauseKey }
        let others = causes.filter { $0.key != focusedCauseKey }
        return focused + others
    }

    var body: some View {
        NavigationStack {
            List(orderedCauses, id: \.key) { cause in
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text(ModerationPresentation.title(for: cause)).appFont(AppTextRole.headline)
                    let description = ModerationPresentation.description(for: cause.definition)
                    if !description.isEmpty {
                        Text(description).appFont(AppTextRole.body)
                    }
                    Text(attribution(for: cause))
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Space.xs)
                .accessibilityElement(children: .combine)
            }
            .settingsPageBackground()
            .navigationTitle("Post Labels")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task { await loadIssuerNames() }
            .onChange(of: appState.userDID) { _, value in
                if value != accountDID { dismiss() }
            }
        }
    }

    private func attribution(for cause: ModerationCause) -> String {
        switch cause.source {
        case .user:
            return String(
                localized: "Self-applied by the author",
                comment: "Label attribution when the post's author applied the content label themselves"
            )
        case .labeler(let did):
            if let creator = services[did]?.creator {
                let name = creator.displayName.flatMap { $0.isEmpty ? nil : $0 }
                let issuer = name.map { "\($0) (@\(creator.handle))" } ?? "@\(creator.handle)"
                return String(
                    localized: "Issued by \(issuer)",
                    comment: "Label attribution naming the moderation service — variable is the labeler name or handle"
                )
            }
            return String(
                localized: "Issued by \(did)",
                comment: "Label attribution naming the moderation service — variable is the labeler name or DID"
            )
        }
    }

    @MainActor
    private func loadIssuerNames() async {
        accountDID = appState.userDID
        let account = appState.userDID
        guard let client = appState.atProtoClient else { return }
        let manager = appState.preferencesManager
        do {
            guard let preferences = try manager.confirmedFeedFilterPreferences() ?? manager.retainedLocalFeedFilterPreferences(),
                  preferences.accountDID == account else { return }
            let loaded = try await ContentLabelDefinitionLookup.subscribedServices(
                appState: appState, preferences: preferences, client: client)
            guard !Task.isCancelled, appState.userDID == account else { return }
            services = loaded
        } catch {
            // The DID stays as the attribution when display metadata is unavailable.
        }
    }
}

/// Fades only a newly revealed branch. Concealment removes content immediately.
/// Child media keeps its identity and receives no layout animation transaction.
private struct PostRevealFadeModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var hasAppeared = false

    private var shouldFade: Bool {
        isEnabled && !voiceOverEnabled
            && (!appState.appSettings.effectiveReduceMotion || appState.appSettings.effectivePrefersCrossfade)
    }

    func body(content: Content) -> some View {
        if !shouldFade {
            content
        } else {
            content
                .compositingGroup()
                .opacity(!hasAppeared ? 0 : 1)
                .onAppear {
                    guard !hasAppeared else { return }
                    #if os(iOS)
                    if CollectionViewCellResizeAnchor.isPerformingResize {
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                hasAppeared = true
                            }
                        }
                        return
                    }
                    #endif
                    withAnimation(.easeInOut(duration: 0.18)) {
                        hasAppeared = true
                    }
                }
        }
    }
}

extension View {
    @ViewBuilder
    func postRevealFade(isEnabled: Bool) -> some View {
        if isEnabled {
            modifier(PostRevealFadeModifier(isEnabled: isEnabled))
        } else {
            self
        }
    }
}
