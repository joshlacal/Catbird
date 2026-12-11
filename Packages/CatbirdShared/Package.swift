// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "CatbirdShared",
  platforms: [
    .iOS(.v18),
    .macOS(.v15),
    .macCatalyst(.v18),
  ],
  products: [
    .library(
      name: "CatbirdShared",
      type: .static,
      targets: ["CatbirdShared"]
    ),
    .library(
      name: "CatbirdSharedIntents",
      type: .static,
      targets: ["CatbirdSharedIntents"]
    ),
  ],
  targets: [
    .target(
      name: "CatbirdShared",
      dependencies: []
    ),
    .target(
      name: "CatbirdSharedIntents",
      dependencies: ["CatbirdShared"]
    ),
    .testTarget(
      name: "CatbirdSharedTests",
      dependencies: ["CatbirdShared"]
    ),
  ]
)
