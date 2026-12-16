//
//  BirdSpinnerLighting.swift
//  Catbird
//
//  The mascot's studio light, rebuilt from the Blender scene the icon was
//  rendered in (Catbird-3D-icon.blend, Cycles, Standard view transform):
//
//  - World, as seen by diffuse rays: a blue gradient that is paler and dimmer
//    overhead and deeper, brighter blue underneath, which gives the head its
//    cool body colour and the blue bounce under the chin.
//  - World, as seen by glossy rays: a broad upper-front softbox and a faint
//    back-left rim, which give the beak and eyes their soft highlights.
//  - A warm sun from the upper right with a 42° angular diameter, so its
//    shading wraps softly instead of ending in a hard terminator.
//
//  RealityKit has one environment for diffuse and specular and its punctual
//  lights are point-sized, so all three are baked into one linear HDR
//  environment and the bird is lit by image-based light alone.
//
//  One environment cannot serve both the matte head and the glossy beak. The
//  head needs the bright sky; mirrored in the beak, that same sky fogs it to
//  the grey of the face behind it, worst head-on where every side of the beak
//  is at a grazing angle. So the beak has an environment of its own (`.beak`):
//  the glossy world Blender showed it, with only a little sky. It stays dark
//  against the face and its top catches the softbox as one broad, soft sheen.
//

import CoreGraphics
import Foundation
import RealityKit
import simd

enum BirdSpinnerLighting {
  /// How much of each part of the Blender world a surface is shown.
  struct Look: Sendable {
    /// The blue gradient sky.
    var sky: Float
    /// The softbox, rim and glossy floor.
    var glossy: Float
    /// The soft sun.
    var sun: Float
    /// Scales the softbox alone, on top of `glossy`.
    var softbox: Float = 1
    let name: String

    /// The matte head, the eyes and everything else. The glossy-only terms
    /// also light the diffuse head here; half strength keeps their highlights
    /// without flattening the body shading.
    static let body = Look(sky: 1, glossy: 0.5, sun: 0.86, name: "BirdSpinnerStudio")
    /// The beak: the glossy world at full strength and a fraction of the sky,
    /// so its reflections stay dark and its top keeps a soft sheen. The sun
    /// is turned down so the sheen never tightens into a hot spot.
    static let beak = Look(sky: 0.16, glossy: 1, sun: 0.45, softbox: 1.5, name: "BirdSpinnerBeakStudio")
  }

  /// Equirectangular resolution. The environment is smooth, so this only
  /// needs to resolve the sun disc and the softbox edge.
  static let width = 256
  static let height = 128

  // MARK: Blender scene values

  /// Diffuse world colour overhead and underneath (Blender `Mix.001`).
  private static let skyTop = SIMD3<Float>(0.88, 0.93, 1.00)
  private static let skyBottom = SIMD3<Float>(0.37, 0.56, 0.89)
  /// Diffuse world strength overhead and underneath (Blender `Map Range.003`).
  private static let skyTopStrength: Float = 0.58
  private static let skyBottomStrength: Float = 0.56

  /// Glossy world colour (Blender `Mix.002` B).
  private static let glossyColor = SIMD3<Float>(0.92, 0.95, 1.00)
  /// Upper-front softbox: direction and the dot-product ramp to its strength.
  private static let softboxDirection = simd_normalize(SIMD3<Float>(0.151, 0.903, 0.402))
  private static let softboxRamp: (from: Float, to: Float, strength: Float) = (0.20, 0.95, 0.45)
  /// Back-left rim.
  private static let rimDirection = simd_normalize(SIMD3<Float>(-0.752, 0.1, -0.652))
  private static let rimRamp: (from: Float, to: Float, strength: Float) = (0.55, 0.95, 0.12)
  /// Glossy floor everywhere (Blender `Math.001`).
  private static let glossyFloor: Float = 0.06
  /// The sun points along (-0.451, -0.551, -0.702); light arrives from the
  /// opposite direction: upper right, in front.
  private static let sunDirection = simd_normalize(SIMD3<Float>(0.451, 0.551, 0.702))
  private static let sunColor = SIMD3<Float>(1.00, 0.95, 0.88)
  /// Irradiance in Blender units (W/m²).
  private static let sunIrradiance: Float = 1.3
  /// Half of the 42° angular diameter.
  private static let sunRadius: Float = 21 * .pi / 180

  // MARK: Environment

  /// Linear radiance toward `direction` (Y up, camera on +Z).
  static func radiance(toward direction: SIMD3<Float>, look: Look = .body) -> SIMD3<Float> {
    let up = min(max((direction.y + 0.8) / 1.6, 0), 1)
    let strength = skyBottomStrength + (skyTopStrength - skyBottomStrength) * up
    let sky = (skyBottom + (skyTop - skyBottom) * up) * strength

    let softbox = ramp(simd_dot(direction, softboxDirection), softboxRamp) * look.softbox
    let rim = ramp(simd_dot(direction, rimDirection), rimRamp)
    let glossy = glossyColor * (glossyFloor + softbox + rim)

    return sky * look.sky + glossy * look.glossy
      + sunColor * sunRadiance(toward: direction) * look.sun
  }

  /// The sun as a disc whose edge fades over its outer third. The radiance is
  /// normalised so the disc delivers `sunIrradiance` head-on.
  private static func sunRadiance(toward direction: SIMD3<Float>) -> Float {
    let angle = acos(min(max(simd_dot(direction, sunDirection), -1), 1))
    let inner = sunRadius * 0.67
    let outer = sunRadius * 1.33
    guard angle < outer else { return 0 }
    let edge = angle <= inner ? 1 : 0.5 + 0.5 * cos(.pi * (angle - inner) / (outer - inner))
    return edge * sunPeakRadiance
  }

  /// Radiance that makes the faded disc integrate to `sunIrradiance`.
  private static let sunPeakRadiance: Float = {
    let steps = 512
    let inner = sunRadius * 0.67
    let outer = sunRadius * 1.33
    var integral: Float = 0
    for step in 0..<steps {
      let angle = outer * (Float(step) + 0.5) / Float(steps)
      let edge = angle <= inner ? 1 : 0.5 + 0.5 * cos(.pi * (angle - inner) / (outer - inner))
      // Solid-angle ring, weighted by the cosine onto a facing surface.
      integral += edge * 2 * .pi * sin(angle) * cos(angle) * (outer / Float(steps))
    }
    return sunIrradiance / integral
  }()

  private static func ramp(_ value: Float, _ ramp: (from: Float, to: Float, strength: Float)) -> Float {
    let t = min(max((value - ramp.from) / (ramp.to - ramp.from), 0), 1)
    return t * ramp.strength
  }

  /// Direction for the centre of equirectangular pixel (`column`, `row`):
  /// row 0 is the zenith and the centre column looks toward -Z.
  static func direction(column: Int, row: Int) -> SIMD3<Float> {
    let u = (Float(column) + 0.5) / Float(width)
    let v = (Float(row) + 0.5) / Float(height)
    let theta = v * .pi
    let phi = (u - 0.5) * 2 * .pi
    return SIMD3(sin(theta) * sin(phi), cos(theta), -sin(theta) * cos(phi))
  }

  /// The environment as a linear 32-bit float RGBA image.
  static func makeImage(look: Look = .body) throws -> CGImage {
    var pixels = [Float](repeating: 1, count: width * height * 4)
    for row in 0..<height {
      for column in 0..<width {
        let value = radiance(toward: direction(column: column, row: row), look: look)
        let index = (row * width + column) * 4
        pixels[index] = value.x
        pixels[index + 1] = value.y
        pixels[index + 2] = value.z
      }
    }
    guard
      let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
      let provider = CGDataProvider(data: Data(bytes: pixels, count: pixels.count * 4) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128,
        bytesPerRow: width * 16, space: space,
        bitmapInfo: CGBitmapInfo(
          rawValue: CGImageAlphaInfo.noneSkipLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw CocoaError(.featureUnsupported) }
    return image
  }

  @MainActor
  static func makeEnvironment(look: Look = .body) async throws -> EnvironmentResource {
    let image = try await Task.detached(priority: .userInitiated) {
      try Self.makeImage(look: look)
    }.value
    return try await EnvironmentResource(equirectangular: image, withName: look.name)
  }
}
