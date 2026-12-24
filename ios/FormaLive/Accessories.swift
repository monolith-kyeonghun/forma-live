import Foundation
import simd

private typealias V3 = SIMD3<Float>

struct StyleVertex {
  var point: SIMD4<Float>  // xyz, material (0 hair, 1 frames, 2 glass, 3 tinted)
  var normal: SIMD4<Float>
  var color: SIMD4<Float>
  var detail: SIMD4<Float>
}

struct Accessories {
  var vertices = [StyleVertex]()
  var indices = [UInt32]()
  private var origin = SIMD3<Float>(0, 310, 26)
  private var headWidth: Float = 78
  private var headTop: Float = 407
  private var eyeHeight: Float = 303
  private var noseDepth: Float = 128

  init(_ look: Appearance, head: [SIMD4<Float>]? = nil) {
    guard look.glasses != .none || look.hair != .none else { return }
    // Local skull proportions are taken from the neutral fitted mesh rather
    // than from the moving mouth, eyelids or camera preview.
    if let head, head.count == 17821 {
      var top: Float = 0
      var width: Float = 0
      var nose: Float = 0
      var highest: Float = 0
      for p in head {
        top = max(top, p.y)
        if p.y > 318 && p.y < 348 { width = max(width, abs(p.x)) }
        if abs(p.x) < 9 && p.y > 296 && p.y < 310 { nose = max(nose, p.z) }
        if abs(p.x) < 10 && p.y > 251 && p.y < 282 && p.z > highest {
          highest = p.z
          eyeHeight = p.y + 35
        }
      }
      headTop = min(430, max(390, top))
      headWidth = min(90, max(67, width))
      noseDepth = min(147, max(113, nose))
      eyeHeight = min(311, max(295, eyeHeight))
      origin.y = eyeHeight + 7
    }
    if look.hair != .none { hair(look) }
    if look.glasses != .none { glasses(look) }
  }

  private mutating func vertex(
    _ point: V3, _ normal: V3, _ color: V3, _ tag: Float,
    _ detail: SIMD4<Float> = .zero
  ) {
    vertices.append(
      StyleVertex(
        point: SIMD4(point, tag), normal: SIMD4(normal, 0),
        color: SIMD4(color, 1), detail: detail))
  }
  private mutating func grid(_ offset: Int, _ nx: Int, _ ny: Int) {
    for j in 0..<ny {
      for i in 0..<nx {
        let a = UInt32(offset + j * (nx + 1) + i)
        let b = a + UInt32(nx + 1)
        indices += [a, b, a + 1, a + 1, b, b + 1]
      }
    }
  }

  private mutating func pipe(_ points: [V3], radii: [Float], color: V3, loop: Bool = false) {
    let offset = vertices.count
    let count = points.count
    let sides = 10
    for i in 0...(loop ? count : count - 1) {
      let j = i % count
      let a = points[loop ? (j + count - 1) % count : max(0, j - 1)]
      let b = points[loop ? (j + 1) % count : min(count - 1, j + 1)]
      let t = simd_normalize(b - a)
      let ref: V3 = loop ? [0, 0, 1] : [0, 1, 0]
      let axis = simd_normalize(simd_cross(t, ref))
      let other = simd_cross(t, axis)
      for k in 0...sides {
        let angle = Float(k) * (2 * Float.pi / Float(sides))
        let n = axis * cos(angle) + other * sin(angle)
        vertex(points[j] + n * radii[j], n, color, 1)
      }
    }
    grid(offset, sides, loop ? count : count - 1)
  }

  private mutating func glasses(_ look: Appearance) {
    let r = look.radius
    let h = look.lensHeight
    let cx = look.lensCenter
    let cy = eyeHeight + look.lensOffset
    let z = noseDepth + 7
    let frame = look.frameColor
    let thick = look.thickness
    let e: Float = look.glasses == .round ? 1 : 0.58
    let count = 88
    let front: (Float) -> Float = { x in z - x * x * 0.00165 }
    var lenses = [[V3]]()
    for s: Float in [-1, 1] {
      var path = [V3]()
      var radii = [Float]()
      for i in 0..<count {
        let a = Float(i) * (2 * Float.pi / Float(count))
        let u = copysign(pow(abs(cos(a)), e), cos(a))
        let v = copysign(pow(abs(sin(a)), e), sin(a))
        let x = s * (cx + r * u * (1 + 0.035 * v))
        let y = cy + h * v + u * 1.25
        path.append([x, y, front(x) + v])
        radii.append(thick * (1 + 0.16 * v))
      }
      pipe(path, radii: radii, color: frame, loop: true)
      lenses.append(path)
      // Rounded hinges and curved arms ending just behind the ears.
      let x0 = cx + r * 0.97
      let hinge = max(headWidth - 5, x0 + 6)
      let y0 = cy + h * 0.43
      let start = V3(s * x0, y0, front(x0))
      let control = V3(s * hinge, y0 + 0.8, front(x0))
      let end = V3(s * (hinge + 2), y0, front(x0) - 12)
      var arm = [V3]()
      var sizes = [Float]()
      for i in 0...8 {
        let t = Float(i) / 8
        arm.append(start * (1 - t) * (1 - t) + control * (2 * t * (1 - t)) + end * t * t)
        sizes.append(max(1.35, thick) * 1.15)
      }
      for i in 1...36 {
        let t = Float(i) / 36
        let x = (hinge + 2) * (1 - t) + (headWidth + 2) * t + 2.8 * sin(.pi * t)
        let y = y0 + (eyeHeight + 4 - y0) * t - 28 * pow(max(0, t - 0.72) / 0.28, 2)
        arm.append([s * x, y, end.z * (1 - t) - 13 * t])
        sizes.append((1.55 + 0.36 * cos(t * 2 * Float.pi)) * min(1, (1.01 - t) * 22))
      }
      pipe(arm, radii: sizes, color: frame)
    }
    var bridge = [V3]()
    let gap = cx - r + 0.8
    for i in 0...20 {
      let t = Float(i) / 10 - 1
      let x = t * gap
      bridge.append([x, cy + 3 + 5 * (1 - t * t), front(x) + 1.7 * (1 - t * t)])
    }
    pipe(bridge, radii: Array(repeating: max(1.1, thick * 0.9), count: bridge.count), color: frame)
    // Draw the translucent lenses after all opaque geometry.
    for (i, path) in lenses.enumerated() {
      let offset = UInt32(vertices.count)
      let x = (i == 0 ? -cx : cx)
      let tag: Float = look.glasses == .shades ? 3 : 2
      vertex([x, cy, front(x) + 0.65], [0, 0, 1], frame, tag)
      for p in path {
        let n = simd_normalize(V3((p.x - x) * 0.006 + p.x * 0.002, (p.y - cy) * 0.006, 1))
        vertex(p, n, frame, tag)
      }
      for j in 0..<count {
        indices += [offset, offset + 1 + UInt32(j), offset + 1 + UInt32((j + 1) % count)]
      }
    }
  }

  private mutating func hair(_ look: Appearance) {
    func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
      let t = min(1, max(0, (x - a) / (b - a)))
      return t * t * (3 - 2 * t)
    }
    let long = look.hair == .long || look.hair == .bob
    let origin = self.origin
    let eye = eyeHeight
    let width = max(headWidth + 4, headWidth + (look.width - 78) * 0.83)
    let height = max(80, headTop - origin.y + (look.height - 102))
    let depth = max(106, noseDepth - origin.z + 5) + min(9, (look.height - 102) * 0.25)
    let fringe = look.hairline
    let swept: Float = fringe.count == 15 && fringe[3] < fringe[11] ? -1 : 1
    let defaultLine: Float = look.hair == .fringe ? 22 : 57
    let tip = long ? min(187, max(69, look.fall)) : min(48, max(15, look.fall))
    func boundary(_ theta: Float) -> Float {
      let a = abs(theta)
      let x = sin(theta)
      let f = min(13.999, max(0, 7 + 9.7 * x))
      let j = Int(f)
      let t = f - Float(j)
      var line = defaultLine + x * 7 * swept + 4 * cos(5 * theta)
      if fringe.count == 15 { line = fringe[j] * (1 - t) + fringe[j + 1] * t }
      // Short cuts expose the ears, longer styles continue down the neck.
      let temple = smooth(0.62, 1.13, a)
      let front = min(70, max(9, line)) * (1 - temple)
      var side: Float = long ? -tip : -tip + 8
      if !long {
        side += 23 * exp(-pow((a - 1.46) / 0.19, 2))
        side -= 41 * smooth(1.65, 2.58, a)
      }
      let edge = 1.5 * sin(theta * 17) + 0.9 * cos(theta * 31) + sin(theta * 48)
      return eye + front + side * temple + edge
    }

    // Parameterize curved locks from crown to hairline and down the back.
    // A continuous dark underlayer covers the scalp between tapered ends.
    func strand(_ theta: Float, _ v: Float, _ length: Float, _ offset: Float) -> (V3, V3) {
      let bottom = boundary(theta) - length
      let extra = max(0, origin.y - bottom)
      let phiMax = acos(min(0.965, max(0, (bottom - origin.y) / height)))
      let arc = phiMax * height
      let traveled = v * (arc + extra)
      let phi = min(phiMax, traveled / height)
      let tail = max(0, traveled - arc)
      let y = origin.y + height * cos(phi) - tail
      let sweep = (1 - v) * (0.66 + 0.12 * sin(theta * 4)) * swept
      let a = theta - sweep + 0.065 * sin(v * 6.28) * sin(theta * 3)
      let radial = pow(max(0, sin(phi)), 0.82)
      let longWeight = long ? smooth(0, 55, tail) : 0
      let shortTaper = long ? 0 : smooth(0, 78, tail)
      let fall = 1 - 0.08 * longWeight - 0.31 * shortTaper
      let wave = (2.2 * sin(tail * 0.060 + theta * 5) - 0.032 * tail) * longWeight
      let front = cos(a) > 0 ? 1 : Float(0.94)
      let rh = width * radial * fall + wave
      let rz = depth * radial * fall * front + wave
      var point = V3(sin(a) * rh, y, origin.z + cos(a) * rz)
      let dir = V3(sin(a) * sin(phi), cos(phi) - 0.16 * shortTaper, cos(a) * sin(phi))
      let n = simd_normalize(dir)
      let tuck =
        (long ? 3 : 9) * smooth(0.93, 1, v) + 5 * (1 - smooth(0.60, 1.18, abs(theta)))
        * smooth(0.92, 1, v)
      point += n * (offset - tuck)
      point.x -= swept * 18 * pow(1 - v, 2)
      return (point, n)
    }
    let sections = 112
    let rows = 35
    let base = vertices.count
    for row in 0...rows {
      let v = Float(row) / Float(rows)
      for i in 0...sections {
        let u = Float(i) / Float(sections)
        let theta = (2 * u - 1) * Float.pi
        let (p, n) = strand(theta, v, -1.3, -0.5)
        vertex(p, n, look.hairColor * 0.62, 0, [u * 86, v, 0, 0])
      }
    }
    grid(base, sections, rows)

    // Each curl has a rounded cross-section, a tapered tip and an independent
    // highlight. Use deterministic phase offsets so the hairstyle never shimmers.
    let locks = 104
    let across = 6
    let pitch = 2 * Float.pi / Float(locks)
    for i in 0..<locks {
      let seed = Float(i)
      let theta = pitch * (seed + 0.12 * sin(13 * seed)) - Float.pi
      let length = (long ? 6 : 3) * sin(23 * seed) + 2 * cos(9 * seed)
      let shade = 0.93 + 0.14 * sin(seed * 17.79) + 0.06 * cos(seed * 3)
      let lift: Float = 2.1 + 0.75 * cos(seed * 4)
      let start = vertices.count
      for j in 0...rows {
        let v = Float(j) / Float(rows)
        let spread = pitch * (0.83 + 0.09 * sin(seed * 5)) * (1 - 0.82 * smooth(0.89, 1, v))
        let center = theta + 0.032 * sin(v * 8 + seed * 2) * sin(v * Float.pi)
        let (anchor, normal) = strand(center, v, length, 0)
        let tangent = simd_normalize(V3(normal.z + 0.00001, 0, -normal.x))
        let halfWidth = max(0.03, spread * simd_length(SIMD2(anchor.x, anchor.z - origin.z)))
        for k in 0...across {
          let t = Float(k) * 2 / Float(across) - 1
          let raised = (1 - t * t) * lift * smooth(0, 0.12, v) * (1 - 0.79 * smooth(0.96, 1, v))
          let p = anchor + tangent * (t * halfWidth) + normal * (raised + 0.2)
          let n = simd_normalize(normal + tangent * (0.44 * t))
          let pigment = look.hairColor * (shade - 0.20 * t * t)
          vertex(p, n, pigment, 0, [seed + 0.5 * t, v, t, 1])
        }
      }
      grid(start, across, rows)
    }
  }
}
