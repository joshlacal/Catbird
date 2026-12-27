import SwiftUI

extension EnvironmentValues {
  /// Extra top clearance below the navigation bar safe area reserved for
  /// hanging header chrome (such as `ChatConversationHeader`'s name capsule).
  @Entry var chatTranscriptTopInset: CGFloat = 0

  /// Extra top clearance below the navigation bar safe area reserved for
  /// banners layered above the transcript (removal, recovery, invite, upload).
  @Entry var chatTranscriptTopBannerInset: CGFloat = 0

  @Entry var chatTranscriptBottomInset: CGFloat = 0
}
