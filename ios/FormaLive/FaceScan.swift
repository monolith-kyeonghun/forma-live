import ARKit
import AVFoundation
import CoreImage
import LiteRT

extension DepthSamples {
  // The depth and RGB images share normalized sensor coordinates. Never
  // hold on to the ARFrame or pass its pixel buffers to the fitting queue.
  init?(frame: ARFrame, cropToSensor: CGAffineTransform) {
    guard let data = frame.capturedDepthData, data.depthDataAccuracy == .absolute,
      abs(frame.timestamp - frame.capturedDepthDataTimestamp) < 0.05
    else { return nil }
    let format = kCVPixelFormatType_DepthFloat32
    guard data.depthDataType == format || data.availableDepthDataTypes.contains(format) else {
      return nil
    }
    let buffer = data.converting(toDepthDataType: format).depthDataMap
    guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let bytes = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let w = CVPixelBufferGetWidth(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    var result = [Float]()
    result.reserveCapacity(w * h)
    for y in 0..<h {
      let row = bytes.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(
        to: Float.self)
      result.append(contentsOf: UnsafeBufferPointer(start: row, count: w))
    }
    self.init(values: result, width: w, height: h, cropToSensor: cropToSensor)
  }

}

struct ScanFrame {
  var pixels: [UInt8]
  var focal: Double
  var center: SIMD2<Double>
  var weights: [String: Float]
  var depth: DepthSamples?
  var portrait: [UInt8]?
  // GLR needs a tight facial crop. Hair needs room above the forehead and at the shoulders.
  static let margin = SIMD3<Float>(0.756, 54.656, 68)

  static func render(_ image: CIImage, toCrop: CGAffineTransform, context: CIContext) -> [UInt8] {
    // The first memory row is the top of the GLR input, i.e. crop coordinate y=0.
    let transform = CGAffineTransform(
      a: 1 / image.extent.width, b: 0, c: 0, d: -1 / image.extent.height, tx: 0, ty: 1
    )
    .concatenating(toCrop)
    .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 448))
    var rgba = [UInt8](repeating: 0, count: 448 * 448 * 4)
    context.render(
      image.transformed(by: transform), toBitmap: &rgba, rowBytes: 448 * 4,
      bounds: CGRect(x: 0, y: 0, width: 448, height: 448), format: .RGBA8,
      colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return rgba
  }

  static func capture(
    _ frame: ARFrame, _ anchor: ARFaceAnchor, _ signal: Signal, _ context: CIContext,
    includeHair: Bool
  ) -> Self? {
    let camera = frame.camera
    let raw = camera.imageResolution
    let size = CGSize(width: min(raw.width, raw.height), height: max(raw.width, raw.height))
    // ARKit handles sensor rotation and mirroring for the exact active camera.
    // Remove the preview mirror so Metal remains the only selfie flip.
    let display = frame.displayTransform(for: .portrait, viewportSize: size)
    let mirror = display.a * display.d - display.b * display.c < 0
    let toPortrait = display.concatenating(
      CGAffineTransform(
        a: mirror ? -size.width : size.width, b: 0, c: 0, d: size.height,
        tx: mirror ? size.width : 0, ty: 0))
    let k = camera.intrinsics
    let focal = CGFloat(k[0, 0] + k[1, 1]) * 0.5
    let principal = CGPoint(x: CGFloat(k[2, 0]) / raw.width, y: CGFloat(k[2, 1]) / raw.height)
      .applying(toPortrait)
    let center = anchor.transform * SIMD4<Float>(0, -0.02, 0.022, 1)
    let p = SIMD3<Float>(center.x, center.y, center.z)
    let distance = CGFloat(-(camera.transform.inverse * center).z)
    guard (0.16...1.05).contains(distance) else { return nil }
    let point = camera.projectPoint(p, orientation: .portrait, viewportSize: size)
    let x = mirror ? size.width - point.x : point.x
    let scale = 448 * distance / (focal * 0.305)
    let crop = CGAffineTransform(
      a: scale, b: 0, c: 0, d: scale, tx: 224 - scale * x, ty: 224 - scale * point.y)
    let sensorToCrop = toPortrait.concatenating(crop)
    let c = principal.applying(crop)
    guard c.x.isFinite, c.y.isFinite, scale.isFinite else { return nil }
    let image = CIImage(cvPixelBuffer: frame.capturedImage)
    let wide = sensorToCrop.concatenating(
      CGAffineTransform(
        a: CGFloat(margin.x), b: 0, c: 0, d: CGFloat(margin.x), tx: CGFloat(margin.y),
        ty: CGFloat(margin.z)))
    return Self(
      pixels: render(image, toCrop: sensorToCrop, context: context),
      focal: focal * scale, center: [c.x, c.y], weights: signal.weights,
      depth: DepthSamples(frame: frame, cropToSensor: sensorToCrop.inverted()),
      portrait: includeHair ? render(image, toCrop: wide, context: context) : nil)
  }
}

final class FaceScan {
  private var model: CompiledModel?
  private var solver: Reconstruction?
  private var front = [UInt8]()
  private var views = [FaceObservation]()
  private var appearance = Appearance()
  private var tone: SIMD4<Float>?

  private func segment(_ frame: ScanFrame, eyes: [SIMD2<Float>]) throws -> PortraitMask? {
    guard let path = Bundle.main.path(forResource: "SelfieMulticlass", ofType: "tflite"),
      let environment = model?.environment
    else { return nil }
    let net = try CompiledModel(filePath: path, environment: environment)
    let pixels = frame.portrait ?? frame.pixels
    var input = [Float](repeating: 0, count: 256 * 256 * 3)
    for y in 0..<256 {
      for x in 0..<256 {
        let i = 4 * ((y * 448 + 224) / 256 * 448 + (x * 448 + 224) / 256)
        for j in 0..<3 { input[3 * (256 * y + x) + j] = Float(pixels[i + j]) / 127.5 - 1 }
      }
    }
    let buffers = try net.createInputBuffers()
    guard let first = buffers.first else { return nil }
    try first.write(input)
    guard let output = try net.run(inputs: buffers).first else { return nil }
    let scores: [Float] = try output.read()
    guard scores.count == 256 * 256 * 6 else { return nil }
    var labels = [UInt8](repeating: 0, count: 256 * 256)
    for i in labels.indices {
      var best = 0
      for j in 1..<6 where scores[6 * i + j] > scores[6 * i + best] { best = j }
      labels[i] = UInt8(best)
    }
    return PortraitMask(
      labels: labels, pixels: pixels, eyes: eyes,
      crop: frame.portrait == nil ? SIMD3(1, 0, 0) : ScanFrame.margin)
  }

  let useColor: Bool
  init(useColor: Bool) { self.useColor = useColor }

  // Exclusively called on the fitting queue. A rejected frame leaves the
  // previous valid reconstruction and the list of accepted views intact.
  func measure(_ frame: ScanFrame) throws -> FaceSurface {
    if model == nil {
      guard let path = Bundle.main.path(forResource: "glr-head-v4", ofType: "tflite") else {
        throw ScanError.resources
      }
      solver = try Reconstruction()
      model = try CompiledModel(filePath: path, environment: LiteRT.Environment())
    }
    guard let model, let solver, frame.pixels.count == 448 * 448 * 4 else {
      throw ScanError.resources
    }
    var rgb = [UInt8](repeating: 0, count: 448 * 448 * 3)
    for i in 0..<(448 * 448) {
      for j in 0..<3 { rgb[3 * i + j] = frame.pixels[4 * i + j] }
    }
    let input = try model.createInputBuffers()
    guard input.count == 1 else { throw ScanError.resources }
    try input[0].write(rgb)
    let outputs = try model.run(inputs: input)
    guard outputs.count >= 2 else { throw ScanError.resources }
    let xy: [Float] = try outputs[0].read()
    let variance: [Float] = try outputs[1].read()
    guard xy.count == 1458, variance.count == 729 else { throw ScanError.resources }
    let targets = solver.map.rows.map { SIMD2(Double(xy[2 * $0]), Double(xy[2 * $0 + 1])) }
    let sigma = solver.map.rows.map { sqrt(Double(variance[$0])) }
    let depths = targets.map { frame.depth?.millimeters($0) }
    let candidate = FaceObservation(
      xy: targets, sigma: sigma, depth: depths,
      expression: solver.motion(frame.weights), focal: frame.focal, center: frame.center)
    let colors = views.isEmpty && useColor ? frame.pixels : front
    let next = views + [candidate]
    var result = try solver.fit(next, color: colors)
    if views.isEmpty, let mask = try? segment(frame, eyes: result.eyePixels) {
      appearance = mask.identify()
      result.rgba = mask.clean(colors, look: appearance)
      tone = mask.skinTone()
    }
    result.appearance = appearance
    if let tone { result.tone = tone }
    views = next
    front = result.rgba
    return result
  }
}

#if targetEnvironment(simulator)
  // Feed locally supplied test renders through the same CPU model and solver
  // as the camera. No fixture images are bundled with the app.
  extension Tracker {
    func testScan() {
      let path = FileManager.default.temporaryDirectory
      let scene = CIContext()
      let scan = FaceScan(useColor: true)
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let single = ProcessInfo.processInfo.arguments.contains("-PortraitTest")
          for name in (single ? ["center"] : ["center", "left", "right"]) {
            guard let image = CIImage(contentsOf: path.appendingPathComponent(name + ".png")) else {
              throw ScanError.resources
            }
            let w = image.extent.width
            let h = image.extent.height
            let scale = 448 / max(w, h)
            let transform = CGAffineTransform(
              a: w * scale, b: 0, c: 0, d: h * scale, tx: 224 - w * scale / 2,
              ty: 224 - h * scale / 2)
            let pixels = ScanFrame.render(image, toCrop: transform, context: scene)
            var view = ScanFrame(
              pixels: pixels, focal: hypot(w, h) * scale * 0.866, center: [224, 224], weights: [:])
            if single {
              let m = ScanFrame.margin
              let extra = CGAffineTransform(
                a: CGFloat(m.x), b: 0, c: 0, d: CGFloat(m.x), tx: CGFloat(m.y), ty: CGFloat(m.z))
              view.portrait = ScanFrame.render(
                image, toCrop: transform.concatenating(extra), context: scene)
            }
            let face = try scan.measure(view)
            print(
              "Forma test views=\(face.views), points=\(face.vertices.count), depth=\(face.usedDepth)"
            )
            print("Portrait test", face.appearance)
            DispatchQueue.main.async { self.applyScan(face) }
          }
        } catch {
          print("Forma test failed: \(error)")
        }
        fflush(stdout)
      }
    }
  }
#endif
