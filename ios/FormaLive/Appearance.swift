import Foundation
import simd

enum Haircut: String, CaseIterable {
  case none = "없음"
  case short = "짧은 머리"
  case fringe = "앞머리"
  case bob = "단발"
  case long = "긴 머리"
}

enum Frames: String, CaseIterable {
  case none = "없음"
  case round = "둥근 테"
  case square = "사각 테"
  case shades = "선글라스"
}

struct StyleChoice: Equatable {
  var hair: Haircut?
  var glasses: Frames?
  var hairColor = 0
  var frameColor = 0
  var volume: Float = 1
  var frameScale: Float = 1
  var frameHeight: Float = 0
  static let hairColors: [SIMD3<Float>] = [
    [0.018, 0.014, 0.013], [0.012, 0.012, 0.016], [0.079, 0.036, 0.020], [0.28, 0.12, 0.045],
    [0.69, 0.45, 0.19], [0.44, 0.43, 0.43],
  ]
  static let frameColors: [SIMD3<Float>] = [
    [0.02, 0.018, 0.02], [0.012, 0.012, 0.015], [0.13, 0.05, 0.025], [0.49, 0.51, 0.58],
    [0.55, 0.32, 0.09],
  ]
}

struct Appearance {
  var hair = Haircut.none
  var glasses = Frames.none
  var hairColor = StyleChoice.hairColors[0]
  var frameColor = StyleChoice.frameColors[0]
  var height: Float = 114
  var width: Float = 86
  var fall: Float = 28
  var hairline = [Float]()
  var radius: Float = 26
  var lensHeight: Float = 20
  var lensCenter: Float = 33
  var lensOffset: Float = 0
  var thickness: Float = 1.5
  var analyzed = false

  func applying(_ choice: StyleChoice) -> Appearance {
    var result = self
    if let hair = choice.hair {
      result.hair = hair
      result.hairline = []
      switch hair {
      case .short:
        result.height = 113
        result.width = 84
        result.fall = 30
      case .fringe:
        result.height = 121
        result.width = 91
        result.fall = 44
      case .bob:
        result.height = 118
        result.width = 94
        result.fall = 109
      case .long:
        result.height = 123
        result.width = 97
        result.fall = 175
      case .none: break
      }
    }
    if let glasses = choice.glasses {
      result.glasses = glasses
      result.radius = glasses == .round ? 24.5 : 27
      result.lensHeight = glasses == .round ? 23 : 18.5
      result.thickness = glasses == .round ? 1.25 : 2
      result.lensOffset = 0
      result.lensCenter = 33
    }
    if choice.hairColor != 0 { result.hairColor = StyleChoice.hairColors[choice.hairColor] }
    if choice.frameColor != 0 { result.frameColor = StyleChoice.frameColors[choice.frameColor] }
    result.height = 102 + (result.height - 102) * choice.volume
    result.width = 78 + (result.width - 78) * choice.volume
    result.radius *= choice.frameScale
    result.lensHeight *= choice.frameScale
    result.lensCenter = max(result.radius + 5, result.lensCenter)
    result.lensOffset += choice.frameHeight
    return result
  }
}

// Work in the eye-line coordinate frame, in nominal head-model millimeters.
// The two observations used for scale are projected from the fitted face.
struct PortraitMask {
  let labels: [UInt8]
  let pixels: [UInt8]
  let center, right, up: SIMD2<Float>
  let crop: SIMD3<Float>

  init?(labels: [UInt8], pixels: [UInt8], eyes: [SIMD2<Float>], crop: SIMD3<Float>) {
    guard labels.count == 256 * 256, pixels.count == 448 * 448 * 4, eyes.count == 2 else {
      return nil
    }
    let x = (eyes[1] - eyes[0]) * (crop.x / 62)
    guard (0.35...4.0).contains(simd_length(x)) else { return nil }
    self.labels = labels
    self.pixels = pixels
    self.crop = crop
    center = (eyes[0] + eyes[1]) * (crop.x / 2) + SIMD2(crop.y, crop.z)
    right = x
    up = SIMD2(x.y, -x.x)
  }

  func index(_ x: Float, _ y: Float) -> Int? {
    let p = center + right * x + up * y
    guard p.x >= 0, p.y >= 0, p.x < 448, p.y < 448 else { return nil }
    return Int(p.y) * 448 + Int(p.x)
  }

  func label(at i: Int) -> UInt8 {
    labels[(i / 448 * 256 / 448) * 256 + (i % 448 * 256 / 448)]
  }

  private func rgb(_ i: Int) -> SIMD3<Float> {
    SIMD3(Float(pixels[i * 4]), Float(pixels[i * 4 + 1]), Float(pixels[i * 4 + 2])) / 255
  }
  private func median(_ colors: [SIMD3<Float>], _ q: Float = 0.5) -> SIMD3<Float> {
    var result = SIMD3<Float>.zero
    for j in 0..<3 {
      let values = colors.map { $0[j] }.sorted()
      let s = values[Int(Float(values.count - 1) * q)]
      result[j] = max(0.007, pow((s + 0.055) / 1.055, 2.4))
    }
    return result
  }

  func skinTone() -> SIMD4<Float>? {
    var skin = [SIMD3<Float>]()
    for x in stride(from: -48, through: 48, by: 2) {
      for y in stride(from: -55, through: 48, by: 2)
      where (abs(x) > 21 && y < -26) || (abs(x) < 28 && y > 25) {
        if let i = index(Float(x), Float(y)), label(at: i) == 3 { skin.append(rgb(i)) }
      }
    }
    return skin.count >= 60 ? SIMD4(median(skin, 0.53), 1) : nil
  }

  func identify() -> Appearance {
    var look = Appearance()
    look.analyzed = true
    var hair = [SIMD3<Float>]()
    var heights = [Int]()
    var widths = [Int]()
    var ends = [Int]()
    var fringe = [[Int]](repeating: [], count: 15)
    var rims = [SIMD3<Float>]()
    var counts = SIMD2<Int>.zero
    var under = SIMD2<Int>.zero
    for y in stride(from: -184, through: 148, by: 2) {
      for x in stride(from: -122, through: 122, by: 2) {
        guard let i = index(Float(x), Float(y)) else { continue }
        let label = label(at: i)
        if label == 1 && (y > 10 || abs(x) > 55) {
          hair.append(rgb(i))
          if y > 50 { heights.append(y) }
          if y > -20 { widths.append(abs(x)) }
          if y < 4 && abs(x) > 60 { ends.append(-y) }
          if abs(x) <= 59 && y >= 8 && y < 99 { fringe[(x + 60) / 8].append(y) }
        }
        if label == 5 && abs(y) <= 27 && abs(x) <= 65 {
          let side = x < 0 ? 0 : 1
          if abs(x) > 9 && abs(x) < 60 { counts[side] += 1 }
          if abs(x) > 11 && abs(x) < 58 && y < -7 { under[side] += 1 }
          rims.append(rgb(i))
        }
      }
    }
    if hair.count > 140 && (heights.count > 85 || ends.count > 120) {
      func quantile(_ a: [Int], _ q: Float, _ fallback: Int) -> Float {
        a.isEmpty ? Float(fallback) : Float(a.sorted()[Int(q * Float(a.count - 1))])
      }
      look.height = min(140, max(107, quantile(heights, 0.97, 110) + 5))
      look.width = min(111, max(81, quantile(widths, 0.97, 81) + 3))
      look.hairColor = median(hair, 0.46)
      // Reduce reflected green cast on dark hair in strongly colored rooms.
      if look.hairColor.y < 0.15 {
        look.hairColor.y = min(look.hairColor.y, max(look.hairColor.x, look.hairColor.z) * 1.04)
      }
      look.fall = ends.count > 62 ? min(185, max(20, quantile(ends, 0.95, 28))) : 21
      // Ignore isolated blobs inside the forehead, smooth the fringe
      // without flattening a part or asymmetry.
      let raw: [Float] = fringe.map { strip in
        guard strip.count >= 8 else { return 75 }
        return max(9, min(74, quantile(strip, 0.06, 60) - 3))
      }
      for j in raw.indices {
        look.hairline.append((raw[max(0, j - 1)] + raw[j] * 2 + raw[min(14, j + 1)]) * 0.25)
      }
      let bangs = look.hairline[2...12].filter { $0 < 36 }.count >= 4
      if look.fall > 115 {
        look.hair = .long
      } else if look.fall > 60 {
        look.hair = .bob
      } else {
        look.hair = bangs ? .fringe : .short
      }
    }

    // "Accessories" also includes headphones, hats and earrings. Require
    // evidence on BOTH sides of the eyes and a plausible lower or outer rim.
    if min(counts.x, counts.y) >= 15, rims.count > 51 {
      let dark = min(counts.x, counts.y) > 235
      var best: Float = -1
      var rectangular = false
      for box in [false, true] {
        let path: [SIMD2<Float>] = (0..<40).map { j in
          let a = Float(j) * (.pi / 20)
          let e: Float = box ? 0.48 : 1
          return SIMD2(copysign(pow(abs(cos(a)), e), cos(a)), copysign(pow(abs(sin(a)), e), sin(a)))
        }
        for center: Float in [30, 33, 36] {
          for w: Float in [22, 24, 26, 28, 30] where center - w >= 4 {
            for h: Float in [14, 17, 20, 23, 26] where h <= w + 1 {
              for offset: Float in [-5, -2, 1, 4] {
                var hits = SIMD2<Float>.zero
                for p in path {
                  for side in 0...1 {
                    let x = (center + w * p.x) * (side == 0 ? -1 : 1)
                    if let i = index(x, offset + h * p.y), label(at: i) == 5 {
                      hits[side] += p.y < -0.35 ? 1.4 : 1
                    }
                  }
                }
                let score = min(hits.x, hits.y) + 0.35 * (hits.x + hits.y)
                if score > best {
                  best = score
                  rectangular = box
                  look.radius = w
                  look.lensHeight = h
                  look.lensCenter = center
                  look.lensOffset = offset
                }
              }
            }
          }
        }
      }
      if dark || (best >= 12 && (min(under.x, under.y) > 3 || best >= 27)) {
        if dark {
          look.glasses = .shades
          look.radius = 27
          look.lensCenter = 33
          look.lensHeight = 21
          look.lensOffset = 0
        } else {
          let ratio = look.lensHeight / look.radius
          look.glasses = (rectangular && ratio < 0.88) || ratio < 0.70 ? .square : .round
        }
        look.thickness = min(2.5, max(1.0, Float(rims.count) / 125))
        look.frameColor = median(rims, 0.20)
      }
    }
    return look
  }

  // Suppress a second, painted rim on the face underneath the 3D frame.
  // Limit interpolation to thin accessory regions and retain the irises.
  func clean(_ input: [UInt8], look: Appearance) -> [UInt8] {
    guard input.count == 448 * 448 * 4, look.glasses != .none || look.hair != .none else {
      return input
    }
    var output = input
    let dark = look.glasses == .shades
    func category(_ x: Int, _ y: Int) -> UInt8 {
      let a = Int(Float(x) * crop.x + crop.y)
      let b = Int(Float(y) * crop.x + crop.z)
      guard (0..<448).contains(a) && (0..<448).contains(b) else { return 0 }
      return label(at: 448 * b + a)
    }
    // Use texture alpha to fall back to the mesh material behind opaque
    // lenses and hair. There is no reliable view of the hidden skin or eyes.
    if dark || look.hair != .none {
      for y in 0..<448 {
        for x in 0..<448 {
          let k = category(x, y)
          guard k == 1 || (k == 5 && dark) else { continue }
          let a = y * 448 + x
          output[4 * a + 3] = 0
        }
      }
      var mask = output
      // Feather the occluded boundary so lens edges are not printed on the cheek.
      for (step, pass) in (dark ? [1, 448, 1, 448, 1, 448] : [1, 448]).enumerated() {
        for i in 3 * 448..<(445 * 448) {
          if (i % 448) < 3 || i % 448 >= 445 { continue }
          var v = 0
          var lowest = 255
          for t in -3...3 {
            let alpha = Int(output[4 * (i + t * pass) + 3])
            v += alpha
            lowest = min(lowest, alpha)
          }
          mask[4 * i + 3] = UInt8(dark && step < 2 ? lowest : v / 7)
        }
        output = mask
      }
    }
    guard look.glasses == .round || look.glasses == .square else { return output }
    func rim(_ x: Int, _ y: Int) -> Bool {
      let a = Int(Float(x) * crop.x + crop.y)
      let b = Int(Float(y) * crop.x + crop.z)
      return (0..<448).contains(a) && (0..<448).contains(b) && label(at: 448 * b + a) == 5
    }
    for y in 12..<436 {
      for x in 12..<436 where rim(x, y) {
        let delta = SIMD2(Float(x), Float(y)) * crop.x + SIMD2(crop.y, crop.z) - center
        let u = abs(simd_dot(delta, right) / simd_length_squared(right))
        let v = abs(simd_dot(delta, up) / simd_length_squared(up))
        if v > 30 || u > 70 || (abs(u - 31) < 13 && v < 6) { continue }
        for d in 1...11 {
          var sum = SIMD3<Int32>.zero
          var n: Int32 = 0
          for (a, b) in [(x + d, y), (x - d, y), (x, y + d), (x, y - d)] where !rim(a, b) {
            let k = 4 * (448 * b + a)
            sum &+= SIMD3(Int32(input[k]), Int32(input[k + 1]), Int32(input[k + 2]))
            n += 1
          }
          if n >= 2 {
            for j in 0..<3 { output[4 * (448 * y + x) + j] = UInt8(sum[j] / n) }
            break
          }
        }
      }
    }
    return output
  }
}
