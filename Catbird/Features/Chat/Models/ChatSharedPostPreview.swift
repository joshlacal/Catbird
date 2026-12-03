import Foundation

/// Preview of a Bluesky post staged in the DM composer (share-to-chat).
/// Only used for display; the wire embed is the post's strong ref.
struct ChatSharedPostPreview: Equatable {
  let authorDisplayName: String?
  let authorHandle: String?
  let text: String?
}
