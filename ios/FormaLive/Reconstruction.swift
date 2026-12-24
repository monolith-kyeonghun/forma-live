import Accelerate
import Foundation
import simd

struct DepthSamples {
  let values: [Float]
  let width, height: Int
  let cropToSensor: CGAffineTransform

  init(values: [Float], width: Int, height: Int, cropToSensor: CGAffineTransform) {
    self.values = values
    self.width = width
    self.height = height
    self.cropToSensor = cropToSensor
  }

  func millimeters(_ xy: SIMD2<Double>) -> Double? {
    let q = CGPoint(x: xy.x, y: xy.y).applying(cropToSensor)
    guard q.x > 0, q.x < 1, q.y > 0, q.y < 1 else { return nil }
    let x = Int(q.x * Double(width))
    let y = Int(q.y * Double(height))
    guard x >= 1, x < width - 1, y >= 1, y < height - 1 else { return nil }
    var local = [Float]()
    for i in y - 1...y + 1 {
      for j in x - 1...x + 1 {
        let z = values[i * width + j]
        if z.isFinite && (0.15...1.1).contains(z) { local.append(z) }
      }
    }
    guard local.count >= 5 else { return nil }
    local.sort()
    guard local[local.count - 2] - local[1] < 0.016 else { return nil }
    return Double(local[local.count / 2]) * 1000
  }
}

enum ScanError: Error { case resources, retry }

struct FaceSurface {
  var vertices: [SIMD4<Float>]
  var uv: [SIMD4<Float>]
  var rgba: [UInt8]
  var tone: SIMD4<Float>
  var views: Int
  var usedDepth: Bool
  var appearance = Appearance()
  var eyePixels = [SIMD2<Float>]()
}

// The sensor and model see exactly the same 448 px crop. Z is optical-axis
// distance in millimeters. A missing measurement is never treated as zero.
struct FaceObservation {
  var xy: [SIMD2<Double>]
  var sigma: [Double]
  var depth: [Double?]
  var expression: [SIMD3<Double>]
  var focal: Double
  var center: SIMD2<Double>
}

struct FitPose {
  var angles: SIMD3<Double>
  var logScale: Double
  var offset: SIMD2<Double>

  var rotation: simd_double3x3 {
    let rx = simd_quatd(angle: angles.x, axis: [1, 0, 0])
    let ry = simd_quatd(angle: angles.y, axis: [0, 1, 0])
    let rz = simd_quatd(angle: angles.z, axis: [0, 0, 1])
    return simd_double3x3(rz * rx * ry)
  }

  mutating func add(_ x: [Double], at j: Int) {
    func step(_ v: Double, _ limit: Double = 0.35) -> Double { max(-limit, min(limit, v)) }
    angles += SIMD3(step(x[j]), step(x[j + 1]), step(x[j + 2]))
    logScale += step(x[j + 3])
    offset += SIMD2(step(x[j + 4], 120), step(x[j + 5], 120))
  }
}

// Keep the 80 identity coefficients common to all views. Pose, perspective
// and the ARKit expression contribution belong to each observation.
final class Reconstruction {
  struct Mapping: Decodable {
    let vertices, rows: [Int]
    let teeth, soft: [[Int]]
  }
  struct Scales: Decodable { let shape: [Double] }
  let map: Mapping
  let base: [SIMD3<Double>]
  let fields: [SIMD3<Double>]
  let rig: FaceRig
  let blob: Data
  private let scales: [Double]
  private let raw: [Int8]
  private let left, right, tip: Int
  static let pivot = SIMD3<Double>(0, 270, 110)

  init(bundle: Bundle = .main, testData: URL? = nil) throws {
    func data(_ name: String, _ ext: String) throws -> Data {
      if let testData {
        let folder = name == "LiveRig" ? "ios/FormaLive/Resources" : "src/web/data"
        return try Data(
          contentsOf: testData.appendingPathComponent(folder + "/" + name + "." + ext))
      }
      guard let url = bundle.url(forResource: name, withExtension: ext) else {
        throw ScanError.resources
      }
      return try Data(contentsOf: url, options: .mappedIfSafe)
    }
    let decoder = JSONDecoder()
    let m = try decoder.decode(Mapping.self, from: data("dense", "json"))
    let s = try decoder.decode(Scales.self, from: data("rig", "json")).shape
    let r = try decoder.decode(FaceRig.self, from: data("LiveRig", "json"))
    let bytes = try data("LiveRig", "bin")
    let q = try data("shape", "bin").withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) }
    guard let start = r.blocks["base"]?.first, let morph = r.blocks["morphs"]?.first,
      bytes.count >= start + 16 * r.count, bytes.count >= morph + 8 * r.tracking.count * r.count,
      q.count == r.count * 3 * s.count, m.vertices.count == m.rows.count,
      m.vertices.count >= 140, m.vertices.allSatisfy({ (0..<r.count).contains($0) }),
      m.rows.allSatisfy({ (0..<729).contains($0) })
    else { throw ScanError.resources }
    let b: [SIMD3<Double>] = bytes.withUnsafeBytes { raw in
      (0..<r.count).map { i in
        let p = raw.loadUnaligned(fromByteOffset: start + 16 * i, as: SIMD4<Float>.self)
        return SIMD3(Double(p.x), Double(p.y), Double(p.z))
      }
    }
    var modes = [SIMD3<Double>]()
    modes.reserveCapacity(s.count * m.vertices.count)
    for i in m.vertices {
      for j in s.indices {
        let k = (j * r.count + i) * 3
        modes.append(SIMD3(Double(q[k]), Double(q[k + 1]), Double(q[k + 2])) * s[j])
      }
    }
    func near(_ p: SIMD3<Double>) -> Int {
      m.vertices.indices.min {
        simd_distance_squared(b[m.vertices[$0]], p) < simd_distance_squared(b[m.vertices[$1]], p)
      }!
    }
    left = near([-44, 300, 106])
    right = near([44, 300, 106])
    tip = near([0, 268, 146])
    map = m
    scales = s
    rig = r
    blob = bytes
    raw = q
    base = b
    fields = modes
  }

  func motion(_ weights: [String: Float]) -> [SIMD3<Double>] {
    var values = [SIMD3<Double>](repeating: .zero, count: rig.count)
    let offset = rig.blocks["morphs"]![0]
    blob.withUnsafeBytes { bytes in
      for (j, key) in rig.tracking.enumerated() {
        guard let weight = weights[key], weight > 0.003 else { continue }
        for i in values.indices {
          let k = offset + 8 * (j * rig.count + i)
          let v = bytes.loadUnaligned(fromByteOffset: k, as: SIMD4<Float16>.self)
          values[i] += SIMD3(Double(v.x), Double(v.y), Double(v.z)) * Double(weight)
        }
      }
    }
    return values
  }

  private func initial(_ view: FaceObservation) throws -> FitPose {
    let d = view.xy[right] - view.xy[left]
    let scale = simd_length(d) / (base[map.vertices[right]].x - base[map.vertices[left]].x)
    guard (0.4...5).contains(scale), view.focal > 120, view.sigma.filter({ $0 < 7 }).count >= 140,
      view.xy.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { throw ScanError.retry }
    return FitPose(angles: [0, 0, -atan2(d.y, d.x)], logScale: log(scale), offset: view.xy[tip])
  }

  // The last column of J is the residual. The final row of JᵀJ contains
  // the right-hand side for the damped Gauss-Newton step.
  private func solve(_ rows: [Double], _ count: Int, _ coeff: [Double], _ prior: Double) throws
    -> [Double]
  {
    let n = coeff.count
    let stride = n + 1
    var a = [Double](repeating: 0, count: stride * stride)
    cblas_dsyrk(
      CblasRowMajor, CblasLower, CblasTrans, Int32(stride), Int32(count),
      1, rows, Int32(stride), 0, &a, Int32(stride))
    var x = Array(a[n * stride..<(n + 1) * stride - 1])
    for i in 0..<n {
      let reg = i < scales.count ? prior : 0
      a[i * stride + i] += reg + 1e-6
      x[i] -= reg * coeff[i]
      for j in 0...i {
        var v = a[i * stride + j]
        for k in 0..<j { v -= a[i * stride + k] * a[j * stride + k] }
        if i == j && !(v > 0) { throw ScanError.retry }
        a[i * stride + j] = i == j ? sqrt(v) : v / a[j * stride + j]
      }
      for j in 0..<i { x[i] -= a[i * stride + j] * x[j] }
      x[i] /= a[i * stride + i]
    }
    for i in (0..<n).reversed() {
      for j in (i + 1)..<n { x[i] -= a[j * stride + i] * x[j] }
      x[i] /= a[i * stride + i]
    }
    guard x.allSatisfy({ $0.isFinite }) else { throw ScanError.retry }
    return x
  }

  func fit(_ views: [FaceObservation], color: [UInt8]) throws -> FaceSurface {
    guard (1...3).contains(views.count) else { throw ScanError.retry }
    if views.contains(where: { $0.depth.contains(where: { $0 != nil }) }) {
      // A poor registration must not corrupt the valid optical fit.
      if let result = try? estimate(views, color: color), result.usedDepth { return result }
      let optical = views.map { input in
        var view = input
        view.depth = Array(repeating: nil, count: input.depth.count)
        return view
      }
      return try estimate(optical, color: color)
    }
    return try estimate(views, color: color)
  }

  private func estimate(_ views: [FaceObservation], color: [UInt8]) throws -> FaceSurface {
    let k = scales.count
    let n = k + 6 * views.count
    let stride = n + 1
    var coeff = [Double](repeating: 0, count: n)
    var poses = try views.map(initial)
    var depthUsed = false
    var depthReady = views.map { view in
      view.depth.compactMap({ $0 }).count >= 80
    }
    var rows = [Double](repeating: 0, count: stride * map.vertices.count * views.count * 3)
    for step in 0..<8 {
      var count = 0
      rows.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
      for (v, view) in views.enumerated() {
        let pose = poses[v]
        let rotation = pose.rotation
        let scale = exp(pose.logScale)
        let distance = view.focal / scale
        let center = pose.offset - view.center
        let start = k + v * 6
        let dr = (0..<3).map { j -> simd_double3x3 in
          var next = pose
          next.angles[j] += 1e-5
          return (next.rotation - rotation) * 1e5
        }
        // Check agreement of the depth profile after initial alignment.
        // A uniform distance offset is expected before solving for scale.
        if step == 3 && depthReady[v] {
          var residuals = [Double]()
          for (i, id) in map.vertices.enumerated() {
            guard view.sigma[i] < 7, let sensor = view.depth[i], sensor.isFinite else { continue }
            var p = base[id] + view.expression[id] - Self.pivot
            for j in 0..<k { p += fields[i * k + j] * coeff[j] }
            residuals.append(sensor - distance + (rotation * p).z)
          }
          residuals.sort()
          let median = residuals.isEmpty ? 0 : residuals[residuals.count / 2]
          depthReady[v] =
            abs(median) < 55
            && residuals.filter({ abs($0 - median) < 7 }).count >= max(80, residuals.count * 2 / 3)
        }
        var error = 0.0
        var used = 0
        var samples = 0
        for (i, id) in map.vertices.enumerated() {
          let sigma = view.sigma[i]
          if !(sigma < 16) { continue }
          var p = base[id] + view.expression[id] - Self.pivot
          for j in 0..<k { p += fields[i * k + j] * coeff[j] }
          let u = rotation * p
          let z = distance - u.z
          guard z > 60, z < 2200 else { throw ScanError.retry }
          let f = view.focal / z
          let projected = (center / scale + SIMD2(u.x, -u.y)) * f
          let residual = view.xy[i] - view.center - projected
          let length = simd_length(residual)
          let noise = hypot(sigma, 0.7 * scale)
          let w = 1 / (noise * sqrt(hypot(1, length / ((step < 2 ? 8 : 3) * noise))))
          if sigma < 7 {
            error += min(length / scale, 20)
            used += 1
          }

          // Wait for alignment before constraining metric Z. Discard large
          // jumps near hair, eyewear and silhouettes, and downweight outliers.
          var dz = 0.0
          var wz = 0.0
          if step >= 3, depthReady[v], sigma < 7, let sensor = view.depth[i] {
            let delta = sensor - z
            if abs(delta) < (step < 5 ? 65 : 18) {
              dz = delta
              wz = 1 / (2.2 * sqrt(hypot(1, delta / 4)))
              if abs(delta) < 9 { samples += 1 }
            }
          }
          let a = count * stride
          let b = a + stride
          let c = b + stride
          rows[a + n] = residual.x * w
          rows[b + n] = residual.y * w
          if wz > 0 { rows[c + n] = dz * wz }
          let dx = rotation.transpose * SIMD3(f, 0, projected.x / z) * w
          let dy = rotation.transpose * SIMD3(0, -f, projected.y / z) * w
          let dd = rotation.transpose * SIMD3(0, 0, -wz)
          for j in 0..<k {
            let field = fields[i * k + j]
            rows[a + j] = simd_dot(dx, field)
            rows[b + j] = simd_dot(dy, field)
            if wz > 0 { rows[c + j] = simd_dot(dd, field) }
          }
          for j in 0..<3 {
            let d = dr[j] * p
            rows[a + start + j] = (f * d.x + projected.x * d.z / z) * w
            rows[b + start + j] = (-f * d.y + projected.y * d.z / z) * w
            if wz > 0 { rows[c + start + j] = -d.z * wz }
          }
          let zoom = (projected - center) * (w * distance / z)
          rows[a + start + 3] = zoom.x
          rows[b + start + 3] = zoom.y
          if wz > 0 { rows[c + start + 3] = -distance * wz }
          rows[a + start + 4] = w * distance / z
          rows[b + start + 5] = w * distance / z
          count += wz > 0 ? 3 : 2
        }
        if step == 7 {
          guard used >= 140, error / Double(used) < 6 else { throw ScanError.retry }
          if depthReady[v] && samples < 80 { throw ScanError.retry }
          depthUsed = depthUsed || samples >= 80
        }
      }
      let delta = try solve(rows, count, coeff, step < 2 ? 6 : 1.2)
      for j in 0..<k { coeff[j] = min(3, max(-3, coeff[j] + min(2, max(-2, delta[j])))) }
      for v in poses.indices { poses[v].add(delta, at: k + 6 * v) }
    }
    guard abs(poses[0].angles.y) < 0.34,
      poses.dropFirst().allSatisfy({
        (0.19...0.93).contains(abs($0.angles.y))
      }), poses.count < 3 || poses[1].angles.y * poses[2].angles.y < 0
    else { throw ScanError.retry }
    var points = base
    for j in 0..<k {
      let factor = coeff[j] * scales[j]
      for i in points.indices {
        let off = 3 * (j * rig.count + i)
        points[i] += SIMD3(Double(raw[off]), Double(raw[off + 1]), Double(raw[off + 2])) * factor
      }
    }
    return surface(points, views[0], poses[0], color, views.count, depthUsed)
  }

  private func surface(
    _ points: [SIMD3<Double>], _ view: FaceObservation, _ pose: FitPose,
    _ rgba: [UInt8], _ views: Int, _ usedDepth: Bool
  ) -> FaceSurface {
    var uv = [SIMD4<Float>](repeating: .zero, count: points.count)
    var tone = SIMD4<Float>(0.48, 0.29, 0.20, 1)
    let r = pose.rotation
    let scale = exp(pose.logScale)
    // Project the eye centers even when the user opts out of the face texture.
    // These coordinates register the larger hair crop without using a second tracker.
    let eyes = [-31.0, 31.0].map { x -> SIMD2<Float> in
      let key = SIMD3(x, 303.0, 111.0)
      let id = map.vertices.min {
        simd_distance_squared(base[$0], key) < simd_distance_squared(base[$1], key)
      }!
      let p = key + points[id] - base[id]
      let q = r * (p - Self.pivot)
      let offset = (pose.offset - view.center) / scale + SIMD2(q.x, -q.y)
      return SIMD2<Float>(view.center + offset * (view.focal / max(20, view.focal / scale - q.z)))
    }
    if rgba.count == 448 * 448 * 4 {
      var samples = [[UInt8]](repeating: [], count: 3)
      for (i, p) in points.enumerated() {
        let q = r * (p + view.expression[i] - Self.pivot)
        let z = view.focal / scale - q.z
        guard z > 20 else { continue }
        let offset = (pose.offset - view.center) / scale + SIMD2(q.x, -q.y)
        let pixel = view.center + offset * (view.focal / z)
        let u = pixel.x / 448
        let v = pixel.y / 448
        guard (0..<1).contains(u), (0..<1).contains(v) else { continue }
        let x = abs(base[i].x)
        let y = base[i].y
        let border = min(
          (y - 183) / 19, (363 - y - 0.006 * x * x) / 24, (base[i].z - 66) / 40, (71 - x) / 20)
        let core = base[i].z > 101 && x < 45 && y > 209 && y < 322
        let w = max(0, min(core ? 1 : border, min(u, 1 - u, v, 1 - v) * 18, 1))
        uv[i] = [Float(u), Float(v), Float(w * w * (3 - 2 * w)), 0]
        if x > 22 && x < 46 && y > 247 && y < 280 && w > 0.8 {
          let start = 4 * (Int(pixel.y) * 448 + Int(pixel.x))
          if rgba[start + 3] > 200 { for j in 0..<3 { samples[j].append(rgba[start + j]) } }
        }
      }
      for j in 0..<3 where !samples[j].isEmpty {
        let c = Float(samples[j].sorted()[samples[j].count / 2]) / 255
        tone[j] = pow((c + 0.055) / 1.055, 2.4)
      }
      for (runs, tag) in [(map.soft, Float(-1)), (map.teeth, Float(-2))] {
        for pair in runs { for i in pair[0]..<pair[1] { uv[i].z = tag } }
      }
    }
    return FaceSurface(
      vertices: points.map { SIMD4(SIMD3<Float>($0), 0) }, uv: uv,
      rgba: rgba, tone: tone, views: views, usedDepth: usedDepth, eyePixels: eyes)
  }
}
