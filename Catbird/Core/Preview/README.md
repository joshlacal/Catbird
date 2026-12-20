# SwiftUI previews

Use the Catbird preview environment to render a view with the same state, navigation, theme and font dependencies it receives in the app.

## Render a view with offline fixtures

Add the `.catbirdEnvironment` trait to a SwiftUI preview. It creates a shared fixture account and injects its environment. You can use it without signing in.

```swift
#Preview(traits: .catbirdEnvironment) {
    Text("Catbird")
}
```

A view using the modifier form can request the same fixture account with `.previewWithAuthenticatedState(mode: .mock)`. The fixture gallery shows how to preview app content. [Preview modifiers](PreviewModifiers.swift) · [Fixture gallery](FixtureGalleryView.swift)

## Preview a signed-in account

Use `.previewWithAuthenticatedState()` when the screen needs a real session. The preview container tries the configured preview credentials first, then asks the app state manager for an authenticated session. If neither is available, the modifier displays its unconfigured state. [Preview container](PreviewContainer.swift) · [Preview authentication](PreviewAuthManager.swift)
