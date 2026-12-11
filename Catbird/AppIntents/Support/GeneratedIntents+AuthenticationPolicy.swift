//
//  GeneratedIntents+AuthenticationPolicy.swift
//  Catbird
//
//  Enforces local device authentication across all 21 Petrel-generated background
//  App Intents without modifying Catbird/AppIntents/Generated/ so future codegen
//  runs preserve lock-screen protection.
//

import AppIntents

extension AuthorPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension BlockProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension DiscoverFeedsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension FollowProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension FollowersIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension FollowingIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension GetProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension GetTimelineIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension LikePostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension LikedPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension MuteActorIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension RepostPostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension SearchPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension SearchProfilesIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension SuggestedProfilesIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnblockProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnfollowProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnlikePostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnmuteActorIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnreadNotificationCountIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

extension UnrepostPostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}
