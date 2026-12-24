import MetalKit
import SwiftUI

struct HeadView: UIViewRepresentable {
  let tracker: Tracker
  func makeCoordinator() -> Renderer { Renderer(tracker: tracker) }
  func makeUIView(context: Context) -> MTKView {
    let canvas = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    canvas.isOpaque = false
    canvas.backgroundColor = .clear
    canvas.clearColor = MTLClearColorMake(0, 0, 0, 0)
    canvas.depthStencilPixelFormat = .depth32Float
    canvas.colorPixelFormat = .bgra8Unorm_srgb
    canvas.sampleCount = canvas.device?.supportsTextureSampleCount(4) == true ? 4 : 1
    canvas.preferredFramesPerSecond = 60
    do {
      try context.coordinator.prepare(canvas)
      canvas.delegate = context.coordinator
    } catch {
      DispatchQueue.main.async { tracker.error = "3D 모델을 열지 못했습니다. " + error.localizedDescription }
    }
    return canvas
  }
  func updateUIView(_ canvas: MTKView, context: Context) {
    canvas.preferredFramesPerSecond = tracker.running ? 60 : 30
  }
}

final class Renderer: NSObject, MTKViewDelegate {
  private let tracker: Tracker
  private let rig = FaceRig.shared
  private var queue: MTLCommandQueue!
  private var buffers = [String: MTLBuffer]()
  private var rest: MTLBuffer!
  private var points: MTLBuffer!
  private var faceUV: MTLBuffer?
  private var photo: MTLTexture?
  private var blank: MTLTexture!
  private var depth: MTLDepthStencilState!
  private var skin: MTLRenderPipelineState!
  private var wire: MTLRenderPipelineState!
  private var overlay: MTLRenderPipelineState!
  private var styleVertices, styleIndices: MTLBuffer?
  private var lastStyle: StyleChoice?
  private var topMargin: Float = 0
  private var deform: MTLComputePipelineState!
  private var personalize: MTLComputePipelineState!
  private var loaded = -1
  private var lastPose: Pose?
  private var lastEdits = [Float]()
  private var lastMode: Tracker.Mode?
  private var lastStrength: Float = 0
  private var lastSize = CGSize.zero
  private var lastFollow = true
  private var needsDraw = true

  init(tracker: Tracker) { self.tracker = tracker }
  enum Failure: Error { case metalUnavailable, invalidModel }
  func prepare(_ canvas: MTKView) throws {
    guard let device = canvas.device, let library = device.makeDefaultLibrary(),
      let commands = device.makeCommandQueue()
    else { throw Failure.metalUnavailable }
    queue = commands
    let placeholder = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
    guard let empty = device.makeTexture(descriptor: placeholder) else {
      throw Failure.metalUnavailable
    }
    blank = empty
    let input = try Data(
      contentsOf: Bundle.main.url(forResource: "LiveRig", withExtension: "bin")!,
      options: .mappedIfSafe)
    try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      for (name, range) in rig.blocks {
        guard range.count == 2, range[0] + range[1] <= input.count,
          let buf = device.makeBuffer(
            bytes: raw.baseAddress!.advanced(by: range[0]), length: range[1],
            options: .storageModeShared)
        else { throw Failure.invalidModel }
        buffers[name] = buf
      }
    }
    let length = rig.count * MemoryLayout<SIMD4<Float>>.stride
    rest = buffers["base"]
    points = device.makeBuffer(length: length, options: .storageModePrivate)
    let desc = MTLDepthStencilDescriptor()
    desc.depthCompareFunction = .lessEqual
    desc.isDepthWriteEnabled = true
    depth = device.makeDepthStencilState(descriptor: desc)
    let pipeline = MTLRenderPipelineDescriptor()
    pipeline.vertexFunction = library.makeFunction(name: "surface")
    pipeline.fragmentFunction = library.makeFunction(name: "clay")
    pipeline.colorAttachments[0].pixelFormat = canvas.colorPixelFormat
    pipeline.depthAttachmentPixelFormat = canvas.depthStencilPixelFormat
    pipeline.rasterSampleCount = canvas.sampleCount
    skin = try device.makeRenderPipelineState(descriptor: pipeline)
    pipeline.fragmentFunction = library.makeFunction(name: "lattice")
    wire = try device.makeRenderPipelineState(descriptor: pipeline)
    pipeline.vertexFunction = library.makeFunction(name: "ornaments")
    pipeline.fragmentFunction = library.makeFunction(name: "finishStyle")
    pipeline.colorAttachments[0].isBlendingEnabled = true
    pipeline.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
    pipeline.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
    pipeline.colorAttachments[0].sourceAlphaBlendFactor = .one
    pipeline.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
    overlay = try device.makeRenderPipelineState(descriptor: pipeline)
    deform = try device.makeComputePipelineState(function: library.makeFunction(name: "deform")!)
    personalize = try device.makeComputePipelineState(
      function: library.makeFunction(name: "personalize")!)
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDraw = true }

  private func dispatch(_ enc: MTLComputeCommandEncoder) {
    enc.dispatchThreads(
      MTLSize(width: rig.count, height: 1, depth: 1),
      threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
    enc.endEncoding()
  }

  private func changeRest(_ command: MTLCommandBuffer) {
    let device = command.device
    let base = buffers["base"]!
    rest = base
    photo = nil
    faceUV = nil
    if let imported = tracker.surface?.vertices ?? tracker.imported {
      if let surface = tracker.surface, !surface.rgba.isEmpty {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: .rgba8Unorm_srgb, width: 448, height: 448, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        photo = device.makeTexture(descriptor: descriptor)
        surface.rgba.withUnsafeBytes { pixels in
          photo?.replace(
            region: MTLRegionMake2D(0, 0, 448, 448), mipmapLevel: 0,
            withBytes: pixels.baseAddress!, bytesPerRow: 448 * 4)
        }
        faceUV = device.makeBuffer(
          bytes: surface.uv, length: base.length, options: .storageModeShared)
      }
      guard let data = device.makeBuffer(length: base.length, options: .storageModeShared) else {
        return
      }
      let src = base.contents().assumingMemoryBound(to: SIMD4<Float>.self)
      let dst = data.contents().assumingMemoryBound(to: SIMD4<Float>.self)
      for i in 0..<rig.count {
        dst[i] = imported[i]
        dst[i].w = src[i].w
      }
      rest = data
    } else if let fit = tracker.fit,
      let target = device.makeBuffer(length: base.length, options: .storageModePrivate),
      let enc = command.makeComputeCommandEncoder()
    {
      let bytes = fit.reference.count * 16
      let ref = device.makeBuffer(bytes: fit.reference, length: bytes, options: [])
      let delta = device.makeBuffer(bytes: fit.displacement, length: bytes, options: [])
      var counts = SIMD2<UInt32>(UInt32(rig.count), UInt32(fit.reference.count))
      enc.setComputePipelineState(personalize)
      enc.setBuffer(base, offset: 0, index: 0)
      enc.setBuffer(ref, offset: 0, index: 1)
      enc.setBuffer(delta, offset: 0, index: 2)
      enc.setBuffer(target, offset: 0, index: 3)
      enc.setBytes(&counts, length: 8, index: 4)
      dispatch(enc)
      rest = target
    }
    loaded = tracker.revision
  }

  private func rebuildStyle() {
    let selected = (tracker.surface?.appearance ?? Appearance()).applying(tracker.style)
    let geometry = Accessories(selected, head: tracker.surface?.vertices ?? tracker.imported)
    lastStyle = tracker.style
    needsDraw = true
    topMargin = 0
    styleVertices = nil
    styleIndices = nil
    guard !geometry.indices.isEmpty else { return }
    let device = queue.device
    styleVertices = device.makeBuffer(
      bytes: geometry.vertices,
      length: MemoryLayout<StyleVertex>.stride * geometry.vertices.count,
      options: .storageModeShared)
    styleIndices = device.makeBuffer(
      bytes: geometry.indices,
      length: 4 * geometry.indices.count, options: .storageModeShared)
    if selected.hair != .none {
      let highest = geometry.vertices.reduce(Float(0)) { max($0, $1.point.y) }
      topMargin = max(4, (highest - 414) * 0.65)
    }
  }

  func draw(in view: MTKView) {
    let size = view.drawableSize
    guard size.width > 0, size.height > 0 else { return }
    if tracker.revision != loaded || tracker.style != lastStyle { rebuildStyle() }
    let signal = tracker.signal()
    let scale = tracker.zoom / max(202 + topMargin, Float(163 * size.height / size.width))
    var pose = Pose()
    pose.view = simd_float4x4(
      simd_quatf(angle: tracker.orbit.y, axis: [1, 0, 0])
        * simd_quatf(angle: tracker.orbit.x, axis: [0, 1, 0]))
    if tracker.followHead {
      pose.rotation = simd_float4x4(signal.orientation)
      pose.translation = SIMD4<Float>(signal.position, 0)
    }
    pose.translation.y -= topMargin * 0.82
    // Mirror the entire rendered head, including asymmetric expressions.
    pose.projection = SIMD4(-scale * Float(size.height / size.width), scale, Float(rig.count), 0)
    pose.gaze = signal.gaze * tracker.strength
    let palette: [SIMD4<Float>] = [
      [0.795, 0.758, 0.742, 0], [0.50, 0.62, 0.82, 0], [0.74, 0.38, 0.24, 0],
      [0.47, 0.41, 0.79, 0],
    ]
    pose.color = palette[tracker.color]
    pose.color.w = tracker.wire ? 1 : 0
    if tracker.showColor, !tracker.wire, let face = tracker.surface, !face.rgba.isEmpty {
      pose.color = face.tone
      pose.color.w = -1
    }
    if !tracker.running, !needsDraw, loaded == tracker.revision, let last = lastPose,
      last.view == pose.view, last.projection.x == pose.projection.x, last.color == pose.color,
      lastEdits == tracker.edits, lastMode == tracker.mode, lastSize == size,
      lastStrength == tracker.strength, lastFollow == tracker.followHead
    {
      return
    }

    guard let command = queue.makeCommandBuffer(), let pass = view.currentRenderPassDescriptor,
      let drawable = view.currentDrawable
    else { return }
    if loaded != tracker.revision { changeRest(command) }
    var active = signal.active(strength: tracker.strength, edits: tracker.edits)
    pose.projection.w = Float(active.count)
    if active.isEmpty { active.append(Active(index: 0, amount: 0)) }
    let stride = MemoryLayout<Pose>.stride
    guard let compute = command.makeComputeCommandEncoder() else { return }
    compute.setComputePipelineState(deform)
    compute.setBuffer(rest, offset: 0, index: 0)
    compute.setBuffer(buffers["joints"], offset: 0, index: 1)
    compute.setBuffer(buffers["morphs"], offset: 0, index: 2)
    compute.setBuffer(points, offset: 0, index: 3)
    active.withUnsafeBytes { compute.setBytes($0.baseAddress!, length: $0.count, index: 4) }
    compute.setBytes(&pose, length: stride, index: 5)
    dispatch(compute)
    guard let render = command.makeRenderCommandEncoder(descriptor: pass) else { return }
    render.setDepthStencilState(depth)
    render.setFrontFacing(.clockwise)
    render.setCullMode(.back)
    render.setRenderPipelineState(skin)
    render.setVertexBuffer(points, offset: 0, index: 0)
    render.setVertexBuffer(buffers["offsets"], offset: 0, index: 1)
    render.setVertexBuffer(buffers["pairs"], offset: 0, index: 2)
    render.setVertexBytes(&pose, length: stride, index: 3)
    render.setVertexBuffer(faceUV ?? buffers["base"], offset: 0, index: 4)
    render.setFragmentTexture(photo ?? blank, index: 0)
    if photo == nil || faceUV == nil { pose.color.w = max(pose.color.w, 0) }
    render.setFragmentBytes(&pose, length: stride, index: 0)
    let tri = buffers["triangles"]!
    render.drawIndexedPrimitives(
      type: .triangle, indexCount: tri.length / 2, indexType: .uint16, indexBuffer: tri,
      indexBufferOffset: 0)
    if tracker.wire {
      let edges = buffers["edges"]!
      render.setDepthBias(-2, slopeScale: -1, clamp: 0)
      render.setRenderPipelineState(wire)
      render.drawIndexedPrimitives(
        type: .line, indexCount: edges.length / 2, indexType: .uint16, indexBuffer: edges,
        indexBufferOffset: 0)
    }
    if let styleVertices, let styleIndices {
      render.setDepthBias(0, slopeScale: 0, clamp: 0)
      render.setCullMode(.none)
      render.setRenderPipelineState(overlay)
      render.setVertexBuffer(styleVertices, offset: 0, index: 0)
      render.drawIndexedPrimitives(
        type: .triangle, indexCount: styleIndices.length / 4,
        indexType: .uint32, indexBuffer: styleIndices, indexBufferOffset: 0)
    }
    render.endEncoding()
    command.present(drawable)
    command.commit()
    needsDraw = false
    lastSize = size
    lastPose = pose
    lastMode = tracker.mode
    lastEdits = tracker.edits
    lastStrength = tracker.strength
    lastFollow = tracker.followHead
  }
}
