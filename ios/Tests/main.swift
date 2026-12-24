import ARKit
import Foundation

let keys: [ARFaceAnchor.BlendShapeLocation] = [
  .browDownLeft, .browOuterUpLeft, .cheekSquintLeft, .eyeBlinkLeft, .eyeSquintLeft, .eyeWideLeft,
  .eyeLookUpLeft, .eyeLookDownLeft, .eyeLookOutLeft, .eyeLookInLeft, .mouthDimpleLeft,
  .mouthFrownLeft, .mouthLowerDownLeft, .mouthPressLeft, .mouthSmileLeft, .mouthStretchLeft,
  .mouthUpperUpLeft, .noseSneerLeft,
  .browDownRight, .browOuterUpRight, .cheekSquintRight, .eyeBlinkRight, .eyeSquintRight,
  .eyeWideRight, .eyeLookUpRight, .eyeLookDownRight, .eyeLookOutRight, .eyeLookInRight,
  .mouthDimpleRight, .mouthFrownRight, .mouthLowerDownRight, .mouthPressRight, .mouthSmileRight,
  .mouthStretchRight, .mouthUpperUpRight, .noseSneerRight,
  .browInnerUp, .cheekPuff, .jawOpen, .jawLeft, .jawRight, .jawForward, .mouthClose, .mouthFunnel,
  .mouthLeft, .mouthRight, .mouthPucker, .mouthRollLower, .mouthRollUpper, .mouthShrugLower,
  .mouthShrugUpper, .tongueOut,
]

let names = keys.map { Signal.channel($0.rawValue) }
let rig = try JSONDecoder().decode(
  FaceRig.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
precondition(Set(names).count == 52 && Set(names) == Set(rig.tracking))
precondition(MemoryLayout<Pose>.stride == 192 && MemoryLayout<Active>.stride == 8)
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
let block = rig.blocks["morphs"]!
precondition(data.count == block[0] + block[1])
precondition(block[1] == rig.count * 8 * (rig.tracking.count + rig.sliders.count))
data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
  for i in 0..<(rig.tracking.count + rig.sliders.count) {
    let start = block[0] + i * rig.count * 8
    var largest: Float = 0
    for j in 0..<rig.count {
      let v = bytes.loadUnaligned(fromByteOffset: start + j * 8, as: SIMD4<Float16>.self)
      let displacement = SIMD4<Float>(v)
      let len = simd_length(displacement)
      precondition(len.isFinite && len < 100)
      largest = max(largest, len)
    }
    precondition(largest > 0.2)
  }
}
print("Validated all 52 ARKit runtime keys, 25 shape controls and Metal buffer layouts")

// Exercise depth sampling in rotated sensor coordinates including holes,
// single-pixel outliers and strong foreground/background boundaries.
var grid = [Float](repeating: 0.42, count: 64)
grid[28] = .nan
grid[36] = 0.85
func readDepth(_ pixels: [Float]) -> Double? {
  let t = CGAffineTransform(a: 0, b: 1 / 448, c: -1 / 448, d: 0, tx: 1, ty: 0)
  let depth = DepthSamples(values: pixels, width: 8, height: 8, cropToSensor: t)
  precondition(depth.millimeters([0, 0]) == nil)
  return depth.millimeters([224, 224])
}
precondition(abs(readDepth(grid)! - 420) < 0.001)
grid[35] = 0.86
precondition(readDepth(grid) == nil)
precondition(readDepth(Array(repeating: .nan, count: 64)) == nil)

let solver = try Reconstruction(testData: URL(fileURLWithPath: CommandLine.arguments[3]))
let ids = solver.map.vertices
let modes = solver.fields.count / ids.count
let truth = ids.enumerated().map { i, id in
  solver.base[id] + solver.fields[i * modes] * 1.1 - solver.fields[i * modes + 3] * 0.9
    + solver.fields[i * modes + 6] * 0.6
}
func observation(yaw: Double, useDepth: Bool) -> FaceObservation {
  let center = SIMD2<Double>(200, 218)
  let focal = 620.0
  let distance = 390.0
  let r = simd_double3x3(simd_quatd(angle: yaw, axis: [0, 1, 0]))
  var xy = [SIMD2<Double>]()
  var depth = [Double?]()
  for (i, vertex) in truth.enumerated() {
    let p = r * (vertex - Reconstruction.pivot)
    let z = distance - p.z
    let observed = center + SIMD2(p.x, -p.y) * (focal / z)
    xy.append(observed + SIMD2(sin(Double(i)), cos(Double(i))) * 0.6)
    depth.append(useDepth ? (i % 13 == 0 ? 880 : z) : nil)
  }
  return FaceObservation(
    xy: xy, sigma: Array(repeating: 1, count: ids.count), depth: depth,
    expression: Array(repeating: .zero, count: rig.count), focal: focal, center: center)
}
let front = observation(yaw: 0, useDepth: false)
let frontDepth = observation(yaw: 0, useDepth: true)
let left = observation(yaw: -0.43, useDepth: false)
let right = observation(yaw: 0.43, useDepth: false)
let photo = try solver.fit([front], color: [])
let metric = try solver.fit([frontDepth], color: [])
let three = try solver.fit([front, left, right], color: [])
let fused = try solver.fit([frontDepth, left, right], color: [])
func meanError(_ face: FaceSurface) -> Double {
  var error = 0.0
  for (i, id) in ids.enumerated() {
    let point = face.vertices[id]
    error += simd_distance(SIMD3(Double(point.x), Double(point.y), Double(point.z)), truth[i])
  }
  return error / Double(ids.count)
}
print("Synthetic shape error (mm)", [photo, metric, three, fused].map(meanError))
precondition(!photo.usedDepth && metric.usedDepth && !three.usedDepth && fused.usedDepth)
precondition(meanError(metric) < meanError(photo) && meanError(fused) < 1)
var bad = frontDepth
bad.depth = Array(repeating: 800, count: ids.count)
let rejected = try solver.fit([bad], color: [])
precondition(!rejected.usedDepth && rejected.vertices == photo.vertices)
let sameSide = try? solver.fit([front, left, left], color: [])
precondition(sameSide == nil)
print(
  "Verified multiview fitting, metric depth fusion, invalid depth fallback and duplicate angle rejection"
)

func testMask(hair: Bool, eyewear: Bool, oneSide: Bool = false) -> PortraitMask {
  let pixels = [UInt8](repeating: 110, count: 448 * 448 * 4)
  var labels = [UInt8](repeating: 3, count: 256 * 256)
  for y in 0..<256 {
    for x in 0..<256 {
      let u = (Float(x) + 0.5) * 1.75 - 224
      let v = 224 - (Float(y) + 0.5) * 1.75
      if hair && abs(u) < 84 && v > 54 && v < 118 { labels[y * 256 + x] = 1 }
      let dist = hypot(abs(u) - 33, v)
      if eyewear && abs(dist - 23) < 1.8 && (!oneSide || u < 0) { labels[y * 256 + x] = 5 }
    }
  }
  return PortraitMask(
    labels: labels, pixels: pixels, eyes: [[193, 224], [255, 224]], crop: [1, 0, 0])!
}
let clear = testMask(hair: false, eyewear: false).identify()
precondition(clear.hair == .none && clear.glasses == .none)
precondition(testMask(hair: false, eyewear: true, oneSide: true).identify().glasses == .none)
let mask = testMask(hair: true, eyewear: true)
let detected = mask.identify()
precondition(detected.hair == .short && detected.glasses == .round)
precondition(mask.clean([], look: detected).isEmpty)
precondition(MemoryLayout<StyleVertex>.stride == 64)
for cut in Haircut.allCases {
  for frame in Frames.allCases {
    var choice = StyleChoice()
    choice.hair = cut
    choice.glasses = frame
    choice.volume = 1.55
    choice.frameScale = 1.17
    let model = Accessories(detected.applying(choice), head: three.vertices)
    precondition(model.indices.isEmpty == (cut == .none && frame == .none))
    precondition(model.indices.allSatisfy { $0 < model.vertices.count })
    precondition(model.indices.count % 3 == 0)
    precondition(
      model.vertices.allSatisfy { simd_length($0.point) < 600 && simd_length($0.normal).isFinite })
  }
}
print("Verified hair masks, two-sided frame detection and 20 manual style combinations")
