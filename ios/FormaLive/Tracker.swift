import ARKit
import AVFoundation
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let formaFace = UTType(exportedAs: "app.formalive.face", conformingTo: .data)
}

final class Tracker: NSObject, ObservableObject, ARSessionDelegate {
  enum Mode { case idle, requesting, searching, live, demo, frozen }
  @Published var mode = Mode.idle
  @Published var preview: CGImage?
  @Published var showPreview = true
  @Published var error: String?
  @Published var settingsNeeded = false
  @Published var strength: Float = 1
  @Published var edits = [Float](repeating: 0, count: FaceRig.shared.sliders.count)
  @Published var wire = false
  @Published var color = 0
  @Published var followHead = true
  @Published var customized = false
  @Published var matched = false
  @Published private(set) var scanHint: String?
  @Published private(set) var surface: FaceSurface?
  @Published var showColor = false
  @Published var wantsColor = true
  @Published var style = StyleChoice()
  private var scanner: FaceScan?
  private var step = 0
  private var steady = 0
  private var previousYaw: Float = 0
  private var firstSide: Float = 0
  private var processing = false
  private var retryAfter = 0.0
  private let fitting = DispatchQueue(label: "app.formalive.scan", qos: .userInitiated)
  var scanning: Bool { scanHint != nil }
  var partial: Bool { step > 0 }
  var canColor: Bool { surface?.rgba.isEmpty == false }
  var shapeName: String {
    if customized { return "가져온 얼굴" }
    if let surface {
      return (surface.usedDepth ? "TrueDepth" : "정밀 맞춤") + " · \(surface.views)방향"
    }
    return matched ? "내 얼굴 맞춤" : "GNM Head"
  }

  private let session = ARSession()
  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private var generation = 0
  private var reference: simd_quatf?
  private var origin = SIMD3<Float>.zero
  private var previousTime = 0.0
  private var previewTime = 0.0
  private var stableFrames = 0
  private var missingFrames = 0
  private var demoStart = 0.0
  private var frozen = Signal()
  private var filtered = Signal()
  private(set) var fit: Fit?
  private(set) var imported: [SIMD4<Float>]?
  private(set) var revision = 0
  var orbit = SIMD2<Float>.zero
  var zoom: Float = 1
  var cameraOn: Bool { mode == .live || mode == .searching }
  var running: Bool { cameraOn || mode == .demo }
  var supported: Bool { ARFaceTrackingConfiguration.isSupported }
  static let hasTrueDepth: Bool = {
    AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) != nil
  }()

  override init() {
    super.init()
    session.delegateQueue = .main
    session.delegate = self
  }

  func start() {
    guard !cameraOn, mode != .requesting else { return }
    guard supported else {
      error = "이 기기는 ARKit 전면 얼굴 추적을 지원하지 않습니다. 표정 체험을 사용할 수 있습니다."
      return
    }
    generation += 1
    let request = generation
    settingsNeeded = false
    mode = .requesting
    AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self, self.generation == request else { return }
        guard granted else {
          self.mode = .idle
          self.settingsNeeded = true
          self.error = "설정에서 Forma Live의 카메라 접근을 허용해 주세요."
          return
        }
        let config = ARFaceTrackingConfiguration()
        if Self.hasTrueDepth,
          let format = ARFaceTrackingConfiguration.supportedVideoFormats.first(where: {
            $0.captureDeviceType == .builtInTrueDepthCamera && $0.captureDevicePosition == .front
          })
        {
          config.videoFormat = format
        }
        config.isLightEstimationEnabled = false
        config.maximumNumberOfTrackedFaces = 1
        self.mode = .searching
        self.reference = nil
        self.filtered = Signal()
        self.previewTime = 0
        self.previousTime = 0
        self.missingFrames = 0
        self.stableFrames = 0
        self.orbit = .zero
        self.session.run(config, options: [.resetTracking, .removeExistingAnchors])
      }
    }
  }

  func demo() {
    stop()
    mode = .demo
    demoStart = CACurrentMediaTime()
  }

  func signal() -> Signal {
    switch mode {
    case .demo: return Signal.demo(at: CACurrentMediaTime() - demoStart)
    case .live, .searching: return filtered
    case .frozen: return frozen
    default: return Signal()
    }
  }

  func stop(freeze: Bool = false) {
    generation += 1
    endScan()
    if freeze { frozen = signal() }
    if cameraOn { session.pause() }
    preview = nil
    filtered = Signal()
    mode = freeze ? .frozen : .idle
  }

  func center() {
    orbit = .zero
    zoom = 1
    reference = nil
    if cameraOn && !customized && surface == nil {
      stableFrames = 0
      matched = false
    }
  }

  func restore() {
    stop()
    style = StyleChoice()
    surface = nil
    showColor = false
    imported = nil
    fit = nil
    revision += 1
    customized = false
    matched = false
    edits = edits.map { _ in 0 }
    center()
  }

  func load(_ url: URL) {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let n = FaceRig.shared.count
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == 8 + n * 12,
      let data = try? Data(contentsOf: url),
      data.prefix(8) == Data("FORMA004".utf8)
    else {
      error = "Forma 웹 편집기에서 내보낸 .forma 파일을 선택해 주세요."
      return
    }
    var points = [SIMD4<Float>]()
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      for i in 0..<n {
        let k = 8 + 12 * i
        let p = SIMD4<Float>(
          raw.loadUnaligned(fromByteOffset: k, as: Float.self),
          raw.loadUnaligned(fromByteOffset: k + 4, as: Float.self),
          raw.loadUnaligned(fromByteOffset: k + 8, as: Float.self), 0)
        guard simd_length(p) < 750 else { return }
        points.append(p)
      }
    }
    guard points.count == n else {
      error = "얼굴 데이터가 손상되었습니다."
      return
    }
    endScan()
    style = StyleChoice()
    surface = nil
    showColor = false
    imported = points
    fit = nil
    customized = true
    matched = false
    revision += 1
    edits = edits.map { _ in 0 }
    center()
  }

  func session(_ session: ARSession, didUpdate frame: ARFrame) {
    guard cameraOn else { return }
    let now = frame.timestamp
    let dt = Float(min(0.1, max(0.001, now - previousTime)))
    previousTime = now
    if showPreview, now - previewTime > 1.0 / 15 {
      previewTime = now
      updatePreview(frame)
    }
    guard let anchor = frame.anchors.compactMap({ $0 as? ARFaceAnchor }).first, anchor.isTracked
    else {
      steady = 0
      missingFrames += 1
      if missingFrames > 3 {
        filtered.approach(Signal(), dt: dt)
        if mode != .searching { mode = .searching }
      }
      if missingFrames > 30 {
        reference = nil
        stableFrames = 0
      }
      return
    }
    missingFrames = 0
    if mode != .live { mode = .live }
    let m = frame.camera.viewMatrix(for: .portrait) * anchor.transform
    let rotation = simd_normalize(simd_quatf(m))
    let location = SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    if reference == nil {
      reference = rotation
      origin = location
    }
    var target = Signal()
    target.orientation = rotation * (reference ?? rotation).inverse
    target.position = simd_clamp(
      (location - origin) * 290, SIMD3(repeating: -24), SIMD3(repeating: 24))
    for (key, value) in anchor.blendShapes {
      target.weights[Signal.channel(key.rawValue)] = value.floatValue
    }
    filtered.approach(target, dt: dt)
    if let scanner {
      updateScan(scanner, frame, anchor, m, target)
    } else if !customized && !matched && surface == nil {
      stableFrames += 1
      if stableFrames == 18 || (stableFrames > 18 && stableFrames % 50 == 0) {
        fitShape(anchor)
      }
    }
  }

  func beginScan() {
    guard cameraOn, !customized, !scanning else { return }
    scanner = FaceScan(useColor: wantsColor)
    scanHint = "정면을 보고 입을 편하게 다물어 주세요"
    orbit = .zero
    zoom = 1
  }

  func endScan() {
    scanner = nil
    scanHint = nil
    step = 0
    steady = 0
    retryAfter = 0
    processing = false
    firstSide = 0
  }

  func basicFit() {
    endScan()
    style = StyleChoice()
    surface = nil
    showColor = false
    fit = nil
    matched = false
    stableFrames = 0
    revision += 1
    center()
  }

  private func updateScan(
    _ scan: FaceScan, _ frame: ARFrame, _ anchor: ARFaceAnchor,
    _ m: simd_float4x4, _ signal: Signal
  ) {
    guard !processing, frame.timestamp >= retryAfter else { return }
    let yaw = atan2(m.columns.2.x, m.columns.2.z)
    let angle = abs(yaw)
    let stable = abs(previousYaw - yaw) < 0.045
    previousYaw = yaw
    let atSide = (0.30...0.63).contains(angle)
    let correct = step == 0 ? angle < 0.18 : atSide && (step == 1 || firstSide * yaw < 0)
    let relaxed =
      ["eyeBlinkLeft", "eyeBlinkRight", "mouthSmileLeft", "mouthSmileRight", "mouthPucker"]
      .allSatisfy { signal.weights[$0, default: 0] < 0.42 }
      && signal.weights["jawOpen", default: 0] < 0.22
    let prefix = "\(step+1)/3  "
    func hint(_ message: String) {
      if scanHint != prefix + message { scanHint = prefix + message }
    }
    let distance = -m.columns.3.z
    if distance < 0.25 || distance > 0.70 {
      steady = 0
      hint(distance < 0.25 ? "조금 더 멀리 이동해 주세요" : "조금 더 가까이 와 주세요")
      return
    }
    if !correct || !stable || abs(m.columns.2.y) > 0.33 || abs(m.columns.0.y) > 0.30 || !relaxed {
      steady = 0
      let prompts = ["카메라를 눈높이에 두고 정면을 보세요", "한쪽으로 약 25° 돌려 주세요", "반대쪽으로 약 25° 돌려 주세요"]
      hint(relaxed ? prompts[step] : "눈을 뜨고 입을 편하게 다물어 주세요")
      return
    }
    steady += 1
    hint("잠시 그대로 계세요")
    guard steady >= 8 else { return }
    if Self.hasTrueDepth, frame.capturedDepthData == nil, steady < 25 { return }
    guard let sample = ScanFrame.capture(frame, anchor, signal, context, includeHair: step == 0)
    else {
      steady = 0
      hint("얼굴을 화면 중앙에 맞춰 주세요")
      return
    }
    if step == 0 {
      reference = simd_normalize(simd_quatf(m))
      origin = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }
    steady = 0
    processing = true
    hint("얼굴형을 계산하고 있습니다")
    fitting.async { [weak self] in
      let result = Result { try scan.measure(sample) }
      DispatchQueue.main.async {
        guard let self, self.scanner === scan else { return }
        self.processing = false
        switch result {
        case .success(let face):
          self.step = face.views
          self.applyScan(face)
          if self.step == 2 { self.firstSide = yaw }
          if self.step == 3 { self.endScan() }
        case .failure(ScanError.retry):
          self.retryAfter = self.previousTime + 1.35
          self.scanHint = "얼굴을 가리지 않고 밝은 곳에서 다시 시도해 주세요"
        case .failure:
          self.endScan()
          self.error = "정밀 분석을 완료하지 못했습니다. 현재 얼굴로 계속합니다."
        }
      }
    }
  }

  func applyScan(_ face: FaceSurface) {
    if face.views == 1 { style = StyleChoice() }
    surface = face
    showColor = !face.rgba.isEmpty
    wire = false
    fit = nil
    matched = true
    revision += 1
  }

  // Subtract ARKit's expression-only mesh from the measured mesh so a smile
  // during calibration is not mistaken for permanent face shape.
  private func fitShape(_ anchor: ARFaceAnchor) {
    guard let neutral = ARFaceGeometry(blendShapes: [:]),
      let expressive = ARFaceGeometry(blendShapes: anchor.blendShapes)
    else { return }
    let base = neutral.vertices
    let measured = anchor.geometry.vertices
    let predicted = expressive.vertices
    guard base.count == measured.count, base.count == predicted.count,
      let tip = base.max(by: { $0.z < $1.z })
    else { return }
    let nose = SIMD3<Float>(0, 268.34, 146.5)
    let ref = base.map { SIMD4<Float>(($0 - tip) * 1000 + nose, 0) }
    let diff = zip(measured, predicted).map { SIMD4<Float>(($0 - $1) * 1000, 0) }
    fit = Fit(reference: ref, displacement: diff)
    matched = true
    revision += 1
  }

  private func updatePreview(_ frame: ARFrame) {
    // ARKit's display transform includes sensor orientation, selfie mirroring
    // and aspect fill. Convert normalized top-left axes to Core Image axes.
    let input = CIImage(cvPixelBuffer: frame.capturedImage)
    let size = CGSize(width: 210, height: 280)
    let transform = CGAffineTransform(
      a: 1 / input.extent.width, b: 0, c: 0, d: -1 / input.extent.height, tx: 0, ty: 1
    )
    .concatenating(frame.displayTransform(for: .portrait, viewportSize: size))
    .concatenating(
      CGAffineTransform(a: size.width, b: 0, c: 0, d: -size.height, tx: 0, ty: size.height))
    preview = context.createCGImage(
      input.transformed(by: transform), from: CGRect(origin: .zero, size: size))
  }

  func sessionWasInterrupted(_ session: ARSession) {
    if cameraOn { stop() }
  }
  func session(_ session: ARSession, didFailWithError error: Error) {
    guard cameraOn else { return }
    stop()
    self.error = "얼굴 추적을 중지했습니다. 카메라를 사용하는 다른 앱을 닫고 다시 시작해 주세요.\n" + error.localizedDescription
  }
}
