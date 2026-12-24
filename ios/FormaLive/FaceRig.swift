import Foundation
import simd

struct FaceRig: Decodable {
  let count: Int
  let tracking: [String]
  let sliders: [String]
  let blocks: [String: [Int]]

  static let shared: FaceRig = {
    let url = Bundle.main.url(forResource: "LiveRig", withExtension: "json")!
    return try! JSONDecoder().decode(FaceRig.self, from: Data(contentsOf: url))
  }()
}

struct Active {
  var index: UInt32
  var amount: Float
}

struct Pose {
  var rotation = matrix_identity_float4x4
  var view = matrix_identity_float4x4
  var projection = SIMD4<Float>.zero
  var gaze = SIMD4<Float>.zero
  var color = SIMD4<Float>(0.795, 0.758, 0.742, 0)
  var translation = SIMD4<Float>.zero
}

struct Signal {
  // ARKit names paired regions "eyeBlink_L" / "eyeBlink_R" at runtime.
  // Directional names without the underscore (e.g. mouthLeft) stay intact.
  static func channel(_ key: String) -> String {
    if key.hasSuffix("_L") { return String(key.dropLast(2)) + "Left" }
    if key.hasSuffix("_R") { return String(key.dropLast(2)) + "Right" }
    return key
  }

  var weights = [String: Float]()
  var orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
  var position = SIMD3<Float>.zero

  // Smooth noisy coefficients by time, allowing blinks to react faster.
  mutating func approach(_ input: Signal, dt: Float) {
    func factor(_ rate: Float) -> Float { 1 - exp(-rate * dt) }
    orientation = simd_slerp(orientation, input.orientation, factor(24))
    position += (input.position - position) * factor(16)
    for key in FaceRig.shared.tracking {
      let old = weights[key] ?? 0
      let target = min(1, max(0, input.weights[key] ?? 0))
      weights[key] = old + (target - old) * factor(key.hasPrefix("eyeBlink") ? 52 : 28)
    }
  }

  func active(strength: Float, edits: [Float]) -> [Active] {
    let rig = FaceRig.shared
    var result: [Active] = []
    func add(_ index: Int, _ amount: Float) {
      if abs(amount) > 0.003 { result.append(Active(index: UInt32(index), amount: amount)) }
    }
    for (i, key) in rig.tracking.enumerated() {
      var v = weights[key, default: 0]
      if key.hasPrefix("eyeLook") || key.hasPrefix("eyeSquint") || key.hasPrefix("eyeWide") {
        let blink = weights[key.hasSuffix("Left") ? "eyeBlinkLeft" : "eyeBlinkRight", default: 0]
        v *= max(0, 1 - blink)
      }
      if key == "mouthClose" { v = min(v, weights["jawOpen", default: 0] * 1.5 + 0.08) }
      add(i, min(1, v * strength))
    }
    for (i, value) in edits.enumerated() { add(rig.tracking.count + i, value) }
    return result
  }

  var gaze: SIMD4<Float> {
    func axis(_ plus: String, _ minus: String, _ side: String) -> Float {
      let a = weights["eyeLook" + plus + side, default: 0]
      let b = weights["eyeLook" + minus + side, default: 0]
      return (a - b) * 0.38
    }
    return SIMD4(
      axis("Out", "In", "Left"), axis("Up", "Down", "Left"),
      axis("In", "Out", "Right"), axis("Up", "Down", "Right"))
  }

  static func demo(at time: Double) -> Self {
    let t = Float(time)
    func beat(_ when: Float, _ width: Float) -> Float {
      let d = (t.truncatingRemainder(dividingBy: 9) - when) / width
      return exp(-d * d)
    }
    let smile = beat(2.3, 1.25)
    let blink = beat(1, 0.085) + beat(5.4, 0.105)
    let wow = beat(4.8, 0.68)
    let weights: [String: Float] = [
      "mouthSmileLeft": smile * 0.91, "mouthSmileRight": smile * 0.84,
      "eyeBlinkLeft": blink + beat(3.15, 0.23), "eyeBlinkRight": blink,
      "jawOpen": smile * 0.19 + wow * 0.72 + beat(7.3, 0.34) * 0.26,
      "mouthPucker": beat(6.7, 0.64) * 0.8, "eyeWideLeft": wow, "eyeWideRight": wow,
      "browInnerUp": wow * 0.9, "browOuterUpLeft": smile * 0.6 + wow * 0.72,
      "browOuterUpRight": wow * 0.8,
      "eyeLookOutLeft": max(0, sin(t)) * 0.45, "eyeLookInRight": max(0, sin(t)) * 0.45,
      "eyeLookOutRight": max(0, -sin(t)) * 0.5, "eyeLookInLeft": max(0, -sin(t)) * 0.5,
    ]
    let yaw = simd_quatf(angle: sin(t * 0.9) * 0.39, axis: [0, 1, 0])
    let pitch = simd_quatf(angle: sin(t * 1.45) * 0.105, axis: [1, 0, 0])
    let roll = simd_quatf(angle: cos(t * 0.8) * 0.09, axis: [0, 0, 1])
    return Signal(weights: weights, orientation: yaw * pitch * roll)
  }
}

struct Fit {
  var reference: [SIMD4<Float>]
  var displacement: [SIMD4<Float>]
}
