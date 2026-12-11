/// Umbrella package declaring Catbird's direct third-party SwiftPM dependencies
/// so Dependabot can monitor and update them natively.
@_exported import BluemojiKit
@_exported import CatbirdBrand
@_exported import EmojiKit
@_exported import GRDB
#if os(iOS)
@_exported import LazyPager
@_exported import Mantis
#endif
@_exported import Nuke
@_exported import NukeExtensions
@_exported import NukeUI
@_exported import OrderedCollections
@_exported import SQLCipher
@_exported import Sentry

public enum CatbirdDependenciesMarker {}
