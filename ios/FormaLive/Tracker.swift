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
    if cameraOn && !customized {
      stableFrames = 0
      matched = false
    }
  }

  func restore() {
    stop()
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
    if !customized && !matched {
      stableFrames += 1
      if stableFrames == 18 || (stableFrames > 18 && stableFrames % 50 == 0) {
        fitShape(anchor)
      }
    }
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
