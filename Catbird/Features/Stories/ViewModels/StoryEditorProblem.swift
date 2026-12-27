import Foundation

extension StoryEditorModel {
  enum Problem: Equatable, Identifiable {
    case photoUnreadable, storyFull, cannotShow, cannotFinish

    var id: Self { self }

    var message: LocalizedStringResource {
      switch self {
      case .photoUnreadable: "That photo couldn’t be opened. Try another one."
      case .storyFull: "This story has as many layers as it can hold. Delete one to add another."
      case .cannotShow: "Part of this story can’t be shown. Undo the last change or delete a layer."
      case .cannotFinish: "Your story couldn’t be finished. Try again."
      }
    }
  }
}
