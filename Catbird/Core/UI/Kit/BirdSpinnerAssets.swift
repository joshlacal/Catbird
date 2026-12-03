//
//  BirdSpinnerAssets.swift
//  Catbird
//
//  Loads the 3D mascot (`Resources/Models/Catbird.usdz`) once and hands every
//  BirdSpinner a cheap clone: clones share mesh, texture and material
//  resources, so N spinners cost one model in memory. Also builds the studio
//  environments (`BirdSpinnerLighting`) the spinners share.
//

import Foundation
import RealityKit

@MainActor
enum BirdSpinnerAssets {
  /// Emissive strength of the eye gradient. The exported 1.0 reads as a
  /// glowing LED under real-time lighting; ~0.3 keeps a subtle inner sheen.
  static let eyeGlowIntensity: Float = 0.3
  /// Emissive strength of the eye glints. The exported 1.0 comes out of
  /// RealityKit's tone mapping as light grey; 2.5 lands them on white, the
  /// sparkle they have in the Blender render.
  static let glintIntensity: Float = 2.5

  private static var templateTask: Task<Entity, Error>?
  private static var environmentTask: Task<EnvironmentResource, Error>?
  private static var beakEnvironmentTask: Task<EnvironmentResource, Error>?

  /// Name of the beak's entity in the model.
  static let beakName = "Beak"

  /// A fresh clone of the bird, normalised to 1 unit tall, centred on the
  /// origin, Y up, beak toward +Z.
  static func makeBird() async throws -> Entity {
    let task = templateTask ?? Task { try await loadTemplate() }
    templateTask = task
    do {
      return try await task.value.clone(recursive: true)
    } catch {
      templateTask = nil  // allow a retry on the next appearance
      throw error
    }
  }

  /// The studio light rebuilt from the Blender icon scene; the bird's only light.
  static func studioEnvironment() async throws -> EnvironmentResource {
    let task = environmentTask ?? Task { try await BirdSpinnerLighting.makeEnvironment() }
    environmentTask = task
    return try await task.value
  }

  /// The beak's own studio light; see `BirdSpinnerLighting.Look.beak`.
  static func beakEnvironment() async throws -> EnvironmentResource {
    let task = beakEnvironmentTask ?? Task { try await BirdSpinnerLighting.makeEnvironment(look: .beak) }
    beakEnvironmentTask = task
    return try await task.value
  }

  private static func loadTemplate() async throws -> Entity {
    guard let url = Bundle.main.url(forResource: "Catbird", withExtension: "usdz") else {
      throw CocoaError(.fileNoSuchFile)
    }
    let model = try await Entity(contentsOf: url)
    tuneEyes(in: model)
    matchBlenderSpecular(in: model)

    let root = Entity()
    root.name = "BirdSpinnerRoot"
    root.addChild(model)
    // Size by the whole bird, but pivot on the centre of the head (the
    // gumdrop), so turning reads as the bird looking around rather than the
    // protruding beak dragging the whole model around a shifted axis.
    let bounds = model.visualBounds(relativeTo: root)
    let height = max(bounds.extents.y, .ulpOfOne)
    let scale = 1 / height
    let pivot = model.findEntity(named: "Head")?.visualBounds(relativeTo: root).center ?? bounds.center
    model.scale *= SIMD3(repeating: scale)
    model.position = -pivot * scale
    return root
  }

  /// Dims the eyes' inner glow and brightens their glints.
  private static func tuneEyes(in entity: Entity) {
    let name = entity.name
    if name.hasPrefix("Eye"), var model = entity.components[ModelComponent.self] {
      let intensity = name.contains("Glint") ? glintIntensity : eyeGlowIntensity
      model.materials = model.materials.map { material in
        guard var pbr = material as? PhysicallyBasedMaterial else { return material }
        pbr.emissiveIntensity = intensity
        return pbr
      }
      entity.components.set(model)
    }
    for child in entity.children { tuneEyes(in: child) }
  }

  /// RealityKit's default specular (0.5) puts a grazing sheen on the matte
  /// head that the Blender material (Specular IOR Level 0) never had; the beak
  /// keeps Blender's 0.4.
  private static func matchBlenderSpecular(in entity: Entity) {
    let specular: Float? = switch entity.name {
    case "Head": 0
    case beakName: 0.4
    default: nil
    }
    if let specular, var model = entity.components[ModelComponent.self] {
      model.materials = model.materials.map { material in
        guard var pbr = material as? PhysicallyBasedMaterial else { return material }
        pbr.specular = .init(floatLiteral: specular)
        return pbr
      }
      entity.components.set(model)
    }
    for child in entity.children { matchBlenderSpecular(in: child) }
  }
}
