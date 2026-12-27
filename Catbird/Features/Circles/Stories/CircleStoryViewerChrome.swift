import Petrel
import SwiftUI

/// Progress, who and how long, and the story's actions.
struct CircleStoryHeader: View {
  let model: CircleStoryViewerModel
  /// Set while a dialog or sheet is up, so the story waits.
  @Binding var isAsking: Bool

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var showingActions = false
  @State private var reporting: ReportedStory?

  private struct ReportedStory: Identifiable {
    let story: CircleStory
    var id: String { story.id }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CircleStoryProgressSegments(
        count: model.segmentCount, index: model.segmentIndex,
        // Without a timer the current segment is full, so it still marks the place.
        progress: model.advancesAutomatically ? model.progress : 1)
      // Large text needs the whole width, so the buttons move above it.
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.sm) {
          HStack(spacing: Space.sm) {
            avatar
            Spacer()
            buttons
          }
          titles
        }
      } else {
        HStack(spacing: Space.sm) {
          avatar
          titles
          Spacer()
          buttons
        }
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .modifier(WindowControlsClearance())
    .onChange(of: showingActions) { updateAsking() }
    .onChange(of: reporting?.id) { updateAsking() }
    .sheet(item: $reporting) { reported in
      CircleReportView(story: reported.story)
        .environment(appState)
    }
  }

  private func updateAsking() {
    isAsking = showingActions || reporting != nil
  }

  @ViewBuilder private var avatar: some View {
    if let author = model.current?.author {
      CatbirdAvatar(
        url: (author.avatar?.uriString()).flatMap { URL(string: $0) },
        displayName: author.displayName, handle: author.handle.description,
        size: AvatarSize.sm, did: author.did.didString(), labels: author.labels
      )
      .accessibilityHidden(true)
    }
  }

  private var titles: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(verbatim: model.current?.circle.name ?? "")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      Text(verbatim: detail)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("circles.story.title")
  }

  private var detail: String {
    guard let story = model.current else { return "" }
    var parts = [story.author.displayName ?? "@\(story.author.handle)"]
    if let left = model.timeLeft, left > 0 {
      let time = Duration.seconds(max(60, left)).formatted(
        .units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 1))
      let remaining = String(localized: "\(time) left", comment: "Time until a story ends — %@ is a short duration.")
      parts.append(remaining)
    }
    if model.isManuallyPaused {
      parts.append(String(localized: "Paused", comment: "Shown in the story header when playback is manually paused."))
    }
    return parts.joined(separator: " · ")
  }

  private var buttons: some View {
    HStack(spacing: Space.sm) {
      if model.isDeleting {
        ProgressView()
          .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      } else {
        CatbirdIconButton(systemImage: "ellipsis", label: "Story actions", style: .muted) {
          showingActions = true
        }
        .accessibilityIdentifier("circles.story.actions")
        .confirmationDialog(dialogTitle, isPresented: $showingActions, titleVisibility: .visible) {
          actions
        } message: {
          if model.isOwn {
            Text(
              "It ends at once for everyone who hasn’t opened it.",
              comment: "Explains what deleting a story does.")
          }
        }
      }
      CatbirdIconButton(systemImage: "xmark", label: "Close", style: .muted) { model.close() }
        // Also asks for Escape as a key command, beside the viewer's key press.
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("circles.story.close")
    }
  }

  private var dialogTitle: Text {
    model.isOwn
      ? Text("Delete this story?", comment: "Title when deleting your own story.")
      : Text("Story actions", comment: "Title of the actions for someone else’s story.")
  }

  @ViewBuilder private var actions: some View {
    if model.isOwn {
      Button(role: .destructive) {
        Task { await model.deleteCurrent() }
      } label: {
        Text("Delete Story", comment: "Deletes your own story.")
      }
    } else {
      Button {
        reporting = model.current.map(ReportedStory.init)
      } label: {
        Text("Report Story", comment: "Reports someone’s story to moderation.")
      }
    }
  }
}

private struct CircleStoryProgressSegments: View {
  let count: Int
  let index: Int
  let progress: Double

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.xs) {
      ForEach(0..<count, id: \.self) { segment in
        Capsule()
          .fill(theme.text(.disabled))
          .overlay(alignment: .leading) {
            GeometryReader { proxy in
              Capsule()
                .fill(theme.text(.primary))
                .frame(width: proxy.size.width * fill(of: segment))
            }
          }
          .frame(height: Space.xs)
      }
    }
    .allowsHitTesting(false)
    .accessibilityElement()
    .accessibilityLabel(
      Text(
        "Story \(index + 1) of \(count)",
        comment: "Position among a Circle’s stories — %1$lld of %2$lld."))
  }

  private func fill(of segment: Int) -> Double {
    if segment < index { return 1 }
    return segment == index ? progress : 0
  }
}

/// Previous and next for VoiceOver, where taps on the picture don't move.
struct CircleStoryStepButtons: View {
  let model: CircleStoryViewerModel

  var body: some View {
    HStack {
      CatbirdIconButton(systemImage: "chevron.left", label: "Previous story", style: .muted) {
        model.previous()
      }
      .accessibilityIdentifier("circles.story.previous")
      Spacer()
      CatbirdIconButton(systemImage: "chevron.right", label: "Next story", style: .muted) {
        model.next()
      }
      .accessibilityIdentifier("circles.story.next")
    }
    .padding(.horizontal, Space.screenMargin)
  }
}
