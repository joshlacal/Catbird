import PetrelCatbird
import SwiftUI

/// The plus sign in the Circles bar. It creates a Circle, and also offers a story once there is a Circle that can hold
/// one.
struct CircleCreateControl: View {
  /// The Circles this account can post a story to.
  let storyCircles: [CircleSummary]
  let onNewCircle: () -> Void
  let onNewStory: (CircleSummary) -> Void

  var body: some View {
    if storyCircles.isEmpty {
      Button(action: onNewCircle) {
        Image(systemName: "plus")
      }
      .accessibilityLabel("Create Circle")
      .accessibilityHint("Opens sheet to create a new named Circle")
    } else {
      Menu {
        Button(action: onNewCircle) {
          Label("New Circle", systemImage: "person.2.badge.plus")
        }
        storyItem
      } label: {
        Image(systemName: "plus")
      }
      .accessibilityLabel(Text("Create", comment: "Accessibility label for the menu that creates a Circle or a story."))
    }
  }

  @ViewBuilder
  private var storyItem: some View {
    if storyCircles.count == 1, let circle = storyCircles.first {
      Button {
        onNewStory(circle)
      } label: {
        storyLabel
      }
    } else {
      Menu {
        ForEach(storyCircles, id: \.uri) { circle in
          Button {
            onNewStory(circle)
          } label: {
            Label(circle.name, systemImage: "lock.fill")
          }
        }
      } label: {
        storyLabel
      }
    }
  }

  private var storyLabel: some View {
    Label {
      Text("New Story", comment: "Starts making a story for a Circle.")
    } icon: {
      Image(systemName: "plus.circle")
    }
  }
}
