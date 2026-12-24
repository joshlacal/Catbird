// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "CatbirdStoryCanvas",
  platforms: [
    .iOS(.v18),
    .macOS(.v15)
  ],
  products: [
    .library(
      name: "CatbirdStoryCanvas",
      targets: ["CatbirdStoryCanvas"]
    )
  ],
  targets: [
    .target(
      name: "CatbirdStoryCanvas",
      resources: [
        .process("Rendering/StoryShaders.metal")
      ]
    ),
    .testTarget(
      name: "CatbirdStoryCanvasTests",
      dependencies: ["CatbirdStoryCanvas"]
    )
  ]
)
