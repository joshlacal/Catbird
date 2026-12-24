import CatbirdStoryCanvas
import Foundation

/// The colors people can pick for ink, text and the page. They're content, so
/// they stay the same in every theme.
struct StorySwatch: Identifiable, Equatable, Sendable {
  let id: String
  let name: LocalizedStringResource
  let color: StoryColor

  static let all: [StorySwatch] = [
    StorySwatch(id: "white", name: "White", color: .white),
    StorySwatch(id: "black", name: "Black", color: .black),
    StorySwatch(id: "slate", name: "Slate", color: StoryColor(red: 0.36, green: 0.41, blue: 0.47)),
    StorySwatch(id: "red", name: "Red", color: StoryColor(red: 0.91, green: 0.26, blue: 0.24)),
    StorySwatch(id: "orange", name: "Orange", color: StoryColor(red: 0.98, green: 0.55, blue: 0.20)),
    StorySwatch(id: "yellow", name: "Yellow", color: StoryColor(red: 1.0, green: 0.82, blue: 0.27)),
    StorySwatch(id: "green", name: "Green", color: StoryColor(red: 0.27, green: 0.70, blue: 0.42)),
    StorySwatch(id: "teal", name: "Teal", color: StoryColor(red: 0.16, green: 0.67, blue: 0.70)),
    StorySwatch(id: "blue", name: "Blue", color: StoryColor(red: 0.23, green: 0.49, blue: 0.95)),
    StorySwatch(id: "purple", name: "Purple", color: StoryColor(red: 0.52, green: 0.36, blue: 0.87)),
    StorySwatch(id: "pink", name: "Pink", color: StoryColor(red: 0.94, green: 0.42, blue: 0.66))
  ]

  static func == (lhs: StorySwatch, rhs: StorySwatch) -> Bool { lhs.id == rhs.id }
}

extension StoryColor {
  /// Black or white, whichever is easier to read on this color.
  var readableInk: StoryColor {
    let brightness = 0.299 * components.x + 0.587 * components.y + 0.114 * components.z
    return brightness > 0.5 ? .black : .white
  }
}

/// A gradient page, named for VoiceOver.
struct StoryBackdrop: Identifiable, Sendable {
  let id: String
  let name: LocalizedStringResource
  let gradient: StoryGradient

  static let all: [StoryBackdrop] = [
    StoryBackdrop(
      id: "dawn", name: "Dawn",
      gradient: StoryGradient(
        from: StoryColor(red: 0.99, green: 0.75, blue: 0.55), to: StoryColor(red: 0.90, green: 0.45, blue: 0.60))),
    StoryBackdrop(
      id: "dusk", name: "Dusk",
      gradient: StoryGradient(
        from: StoryColor(red: 0.25, green: 0.23, blue: 0.50), to: StoryColor(red: 0.85, green: 0.45, blue: 0.50))),
    StoryBackdrop(
      id: "sea", name: "Sea",
      gradient: StoryGradient(
        from: StoryColor(red: 0.45, green: 0.80, blue: 0.85), to: StoryColor(red: 0.12, green: 0.35, blue: 0.65))),
    StoryBackdrop(
      id: "moss", name: "Moss",
      gradient: StoryGradient(
        from: StoryColor(red: 0.70, green: 0.82, blue: 0.50), to: StoryColor(red: 0.15, green: 0.40, blue: 0.33)))
  ]
}
