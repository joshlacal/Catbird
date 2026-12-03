//
//  matte.swift
//
//  Recovers a transparent image of the bird from two screenshots of the same
//  frame, one on a white backdrop and one on black, and writes the launch art
//  at 1x, 2x and 3x. Run by capture.sh.
//
//  For a pixel of colour C and coverage a, the screen shows a*C on black and
//  a*C + (1 - a) on white, so a = 1 - (white - black) and C = black / a.
//
//  usage: matte <white.png> <black.png> <points> <output-dir>
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Bitmap {
  var pixels: [UInt8]
  let width: Int
  let height: Int
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("matte: \(message)\n".utf8))
  exit(1)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func load(_ path: String) -> Bitmap {
  guard
    let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { fail("cannot read \(path)") }
  var bitmap = Bitmap(
    pixels: [UInt8](repeating: 0, count: image.width * image.height * 4),
    width: image.width, height: image.height)
  bitmap.pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(
      data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: sRGB,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }
  return bitmap
}

func makeImage(_ bitmap: Bitmap) -> CGImage {
  let provider = CGDataProvider(data: Data(bitmap.pixels) as CFData)!
  return CGImage(
    width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: bitmap.width * 4, space: sRGB,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

func write(_ image: CGImage, to path: String) {
  let url = URL(fileURLWithPath: path)
  guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { fail("cannot write \(path)") }
  CGImageDestinationAddImage(destination, image, nil)
  if !CGImageDestinationFinalize(destination) { fail("cannot write \(path)") }
}

func scaled(_ image: CGImage, to side: Int) -> CGImage {
  let context = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: sRGB,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.interpolationQuality = .high
  context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
  return context.makeImage()!
}

let arguments = CommandLine.arguments
guard arguments.count == 5, let points = Int(arguments[3]) else {
  fail("usage: matte <white.png> <black.png> <points> <output-dir>")
}
let white = load(arguments[1])
let black = load(arguments[2])
guard white.width == black.width, white.height == black.height else {
  fail("the two screenshots differ in size")
}

// The bird's frame is centred on the screen; screenshots are 3x.
let side = points * 3
let originX = (white.width - side) / 2
let originY = (white.height - side) / 2
guard originX >= 0, originY >= 0 else { fail("the screenshots are smaller than the frame") }

var output = Bitmap(pixels: [UInt8](repeating: 0, count: side * side * 4), width: side, height: side)
var covered = 0
var touchesEdge = false
for row in 0..<side {
  for column in 0..<side {
    let source = ((row + originY) * white.width + column + originX) * 4
    let target = (row * side + column) * 4
    var difference = 0
    for channel in 0..<3 {
      difference += Int(white.pixels[source + channel]) - Int(black.pixels[source + channel])
    }
    let alpha = min(max(1 - Double(difference) / (3 * 255), 0), 1)
    guard alpha > 0.004 else { continue }
    for channel in 0..<3 {
      let colour = Double(black.pixels[source + channel]) / alpha
      output.pixels[target + channel] = UInt8(min(max(colour.rounded(), 0), 255))
    }
    output.pixels[target + 3] = UInt8((alpha * 255).rounded())
    covered += 1
    if row == 0 || column == 0 || row == side - 1 || column == side - 1 { touchesEdge = true }
  }
}
guard covered > side * side / 10 else { fail("no bird found in the frame; did the screen render?") }
if touchesEdge { fail("the bird reaches the edge of the frame; the art would be cut off") }

let full = makeImage(output)
write(full, to: "\(arguments[4])/LaunchIcon@3x.png")
write(scaled(full, to: points * 2), to: "\(arguments[4])/LaunchIcon@2x.png")
write(scaled(full, to: points), to: "\(arguments[4])/LaunchIcon.png")
print("matte: wrote LaunchIcon.png, @2x and @3x (\(side)px, \(covered * 100 / (side * side))% covered)")
