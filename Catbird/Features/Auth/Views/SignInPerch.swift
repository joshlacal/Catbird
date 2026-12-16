import Foundation
import RealityKit

/// A sibling of the bird, in the same world space as its planted feet.
/// Only the shoot and the leaf stalks turn. Each blade is a closed, curved mesh.
@MainActor
final class SignInPerch {
  let root: Entity
  private let shoot: Entity?
  private let leaves: [Entity]
  private var elapsed: Float = 0
  private var reveal: Float = 0
  private var atRest = true

  static func load() async throws -> SignInPerch {
    guard let url = Bundle.main.url(forResource: "Perch", withExtension: "usdz") else {
      throw CocoaError(.fileNoSuchFile)
    }
    let model = try await Entity(contentsOf: url)
    return SignInPerch(root: model)
  }

  private init(root: Entity) {
    self.root = root
    shoot = root.findEntity(named: "Sprig")
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-CatbirdBarePerch") {
        shoot?.isEnabled = false
      }
    #endif
    leaves = ["Laurel", "Reed", "Willow"].compactMap { root.findEntity(named: $0) }
    root.isEnabled = false
  }

  func update(delta: Float, reduceMotion: Bool) {
    let frameDelta: Float = min(max(delta, 0), 1.0 / 15)
    // Wait for the launch portrait to hand off to the live stage.
    if reveal < 1 {
      reveal = reduceMotion ? 1 : min(1, reveal + frameDelta * 2.3)
      root.isEnabled = true
      if reveal == 1 {
        root.components.remove(OpacityComponent.self)
      } else {
        root.components.set(OpacityComponent(opacity: reveal * reveal * (3 - 2 * reveal)))
      }
    }
    guard let shoot, shoot.isEnabled else { return }
    if reduceMotion {
      if !atRest {
        shoot.orientation = simd_quatf()
        for leaf in leaves { leaf.orientation = simd_quatf() }
        atRest = true
      }
      return
    }
    atRest = false
    elapsed = (elapsed + frameDelta).truncatingRemainder(dividingBy: 60)
    // Brief gusts separated by lulls. The free ends lag behind the stem.
    let phase: Float = elapsed * (Float.pi / 30)
    let gust: Float = max(0, sin(phase * 6))
    let strength: Float = 0.14 + 0.86 * gust * gust
    shoot.orientation = simd_quatf(angle: 0.044 * strength * sin(phase * 16), axis: [0, 0, 1])
    for (index, leaf) in leaves.enumerated() {
      let delay = Float(index) * 0.83
      let turn = strength * sin(phase * 18 - delay) * 0.22
      let nod = strength * sin(phase * 13 - delay) * 0.087
      leaf.orientation =
        simd_quatf(angle: nod, axis: [0, 0, 1])
        * simd_quatf(angle: turn, axis: [0, 1, 0])
    }
  }
}
