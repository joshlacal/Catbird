//
//  ThreadManager+Docking.swift
//  Catbird
//
//  Docking inspection helpers kept separate from ThreadManager.swift.
//

import Foundation
import Petrel

extension ThreadManager {
  /// Whether this manager holds already-loaded thread data that can restore instantly
  /// from a docked thread pill without a fresh network fetch.
  var hasReusableThreadData: Bool {
    self.threadData != nil && self.error == nil
  }

  /// Author handle of the loaded depth-0 anchor post, if available.
  var dockedAnchorAuthorHandle: String? {
    guard let anchorItem = self.threadData?.thread.first(where: { $0.depth == 0 }),
      case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = anchorItem.value
    else {
      return nil
    }
    return itemPost.post.author.handle.description
  }
}
