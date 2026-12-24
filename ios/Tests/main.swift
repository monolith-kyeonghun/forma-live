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
