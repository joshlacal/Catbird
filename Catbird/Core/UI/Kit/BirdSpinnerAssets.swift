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
import OSLog
import RealityKit

@MainActor
enum BirdSpinnerAssets {
  private static let logger = Logger(subsystem: "blue.catbird", category: "BirdSpinnerAssets")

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

  /// Releases cached USDZ template and studio IBL tasks under memory pressure.
  /// Any already-mounted `BirdSpinner` keeps rendering with its own cloned
  /// entity and bound `EnvironmentResource` references until it tears down;
  /// subsequent mounts transparently reload on demand.
  static func purgeCachedResources() {
    templateTask?.cancel()
    environmentTask?.cancel()
    beakEnvironmentTask?.cancel()
    templateTask = nil
    environmentTask = nil
    beakEnvironmentTask = nil
    logger.debug("Purged cached BirdSpinner template and IBL tasks under memory pressure")
  }

  /// Starts loading the 3D model and both studio IBL environments concurrently
  /// so their off-main work overlaps instead of serializing across awaits.
  /// Settles all three tasks before rethrowing so failed sibling tasks are cleared
  /// on the first failure instead of burning extra install retry attempts.
  static func loadInstallResources() async throws -> (
    bird: Entity,
    studio: EnvironmentResource,
    beak: EnvironmentResource
  ) {
    if templateTask == nil {
      templateTask = Task { try await loadTemplate() }
    }
    if environmentTask == nil {
      environmentTask = Task { try await BirdSpinnerLighting.makeEnvironment() }
    }
    if beakEnvironmentTask == nil {
      beakEnvironmentTask = Task { try await BirdSpinnerLighting.makeEnvironment(look: .beak) }
    }

    var firstError: Error?
    var loadedBird: Entity?
    var loadedStudio: EnvironmentResource?
    var loadedBeak: EnvironmentResource?

    do { loadedBird = try await makeBird() } catch { firstError = firstError ?? error }
    do { loadedStudio = try await studioEnvironment() } catch { firstError = firstError ?? error }
    do { loadedBeak = try await beakEnvironment() } catch { firstError = firstError ?? error }

    try Task.checkCancellation()

    guard let loadedBird, let loadedStudio, let loadedBeak else {
      throw firstError ?? CocoaError(.featureUnsupported)
    }
    return (loadedBird, loadedStudio, loadedBeak)
  }

  /// A fresh clone of the bird, normalised to 1 unit tall, centred on the
  /// origin, Y up, beak toward +Z.
  static func makeBird() async throws -> Entity {
    let task = templateTask ?? Task { try await loadTemplate() }
    templateTask = task
    do {
      return try await task.value.clone(recursive: true)
    } catch {
      if templateTask == task { templateTask = nil }  // allow retry on next appearance
      logger.error("Failed to load Catbird.usdz template: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  /// The studio light rebuilt from the Blender icon scene; the bird's only light.
  /// Clears its cached task on failure (e.g. Metal GPU restricted while launched
  /// in the background) so subsequent appearances recover without force-restart.
  static func studioEnvironment() async throws -> EnvironmentResource {
    let task = environmentTask ?? Task { try await BirdSpinnerLighting.makeEnvironment() }
    environmentTask = task
    do {
      return try await task.value
    } catch {
      if environmentTask == task { environmentTask = nil }
      logger.error("Failed to build studio IBL environment: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  /// The beak's own studio light; see `BirdSpinnerLighting.Look.beak`.
  static func beakEnvironment() async throws -> EnvironmentResource {
    let task = beakEnvironmentTask ?? Task { try await BirdSpinnerLighting.makeEnvironment(look: .beak) }
    beakEnvironmentTask = task
    do {
      return try await task.value
    } catch {
      if beakEnvironmentTask == task { beakEnvironmentTask = nil }
      logger.error("Failed to build beak IBL environment: \(error.localizedDescription, privacy: .public)")
      throw error
    }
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
    guard bounds.extents.y > 1e-4 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let scale = 1 / bounds.extents.y
    let pivot = model.findEntity(named: "Head")?.visualBounds(relativeTo: root).center ?? bounds.center
    model.scale *= SIMD3(repeating: scale)
    model.position = -pivot * scale
    return root
  }

  /// Dims the eyes' inner glow and brightens their glints. Explicitly matches
  /// `EyeL`, `EyeR`, and `Eye*Glint*` so eyelid prims never receive emissive tuning.
  private static func tuneEyes(in entity: Entity) {
    let name = entity.name
    let isEyeSurface = name == "EyeL" || name == "EyeR"
      || name.hasPrefix("EyeLGlint") || name.hasPrefix("EyeRGlint")
    if isEyeSurface, var model = entity.components[ModelComponent.self] {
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

  /// RealityKit's default specular (0.5) puts a grazing sheen on matte surfaces
  /// (head, eyelids, mouth interior, tongue) that the Blender materials never
  /// had; the glossy outer beak keeps Blender's 0.4. Matches by `Material.name`
  /// first so multi-material `GeomSubset` meshes (`BeakUpper`/`BeakLower`/
  /// `LidUpper`) get exact per-surface specular, with entity-name fallback.
  private static func matchBlenderSpecular(in entity: Entity) {
    if var model = entity.components[ModelComponent.self] {
      var changed = false
      model.materials = model.materials.map { material in
        guard var pbr = material as? PhysicallyBasedMaterial else { return material }
        let targetSpecular: Float?
        if let materialName = pbr.name {
          switch materialName {
          case "CatbirdBeak":
            targetSpecular = 0.4
          case "CatbirdHead", "CatbirdLid", "CatbirdLidRim", "CatbirdMouth", "CatbirdTongue":
            targetSpecular = 0
          default:
            targetSpecular = nil
          }
        } else {
          switch entity.name {
          case "Head": targetSpecular = 0
          case beakName: targetSpecular = 0.4
          default: targetSpecular = nil
          }
        }
        if let targetSpecular {
          pbr.specular = .init(floatLiteral: targetSpecular)
          changed = true
        }
        return pbr
      }
      if changed {
        entity.components.set(model)
      }
    }
    for child in entity.children { matchBlenderSpecular(in: child) }
  }
}
