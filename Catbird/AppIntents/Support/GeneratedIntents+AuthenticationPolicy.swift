//
//  GeneratedIntents+AuthenticationPolicy.swift
//  Catbird
//
//  Enforces local device authentication across all 21 Petrel-generated background
//  App Intents without modifying Catbird/AppIntents/Generated/ so future codegen
//  runs preserve lock-screen protection.
//

import AppIntents

@available(iOS 18.0, *)
extension AuthorPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension BlockProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension DiscoverFeedsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension FollowProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension FollowersIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension FollowingIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension GetProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension GetTimelineIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension LikePostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension LikedPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension MuteActorIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension RepostPostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension SearchPostsIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension SearchProfilesIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension SuggestedProfilesIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnblockProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnfollowProfileIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnlikePostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnmuteActorIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnreadNotificationCountIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}

@available(iOS 18.0, *)
extension UnrepostPostIntent {
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
}
