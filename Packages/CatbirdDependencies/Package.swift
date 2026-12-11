// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "CatbirdDependencies",
  platforms: [
    .iOS(.v18),
    .macOS(.v15),
  ],
  products: [
    .library(
      name: "CatbirdDependencies",
      targets: ["CatbirdDependencies"]
    )
  ],
  dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.8.0"),
    .package(url: "https://github.com/kean/Nuke.git", from: "12.8.0"),
    .package(url: "https://github.com/getsentry/sentry-cocoa", from: "8.56.1"),
    .package(url: "https://github.com/guoyingtao/Mantis", from: "1.7.5"),
    .package(url: "https://github.com/joshlacal/CatbirdBrand.git", from: "0.2.1"),
    .package(
      url: "https://github.com/joshlacal/BluemojiKit",
      revision: "b816b25fdcbed70359979f1ae57ef6e7843334e9"
    ),
    .package(url: "https://github.com/gh123man/LazyPager", from: "1.1.7"),
    .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.4"),
    .package(url: "https://github.com/danielsaidi/EmojiKit.git", from: "2.2.1"),
    .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.11.0"),
  ],
  targets: [
    .target(
      name: "CatbirdDependencies",
      dependencies: [
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "Nuke", package: "Nuke"),
        .product(name: "NukeExtensions", package: "Nuke"),
        .product(name: "NukeUI", package: "Nuke"),
        .product(name: "Sentry", package: "sentry-cocoa"),
        .product(name: "Mantis", package: "Mantis", condition: .when(platforms: [.iOS])),
        .product(name: "CatbirdBrand", package: "CatbirdBrand"),
        .product(name: "BluemojiKit", package: "BluemojiKit"),
        .product(name: "LazyPager", package: "LazyPager", condition: .when(platforms: [.iOS])),
        .product(name: "OrderedCollections", package: "swift-collections"),
        .product(name: "EmojiKit", package: "EmojiKit"),
        .product(name: "SQLCipher", package: "SQLCipher.swift"),
      ]
    )
  ]
)
