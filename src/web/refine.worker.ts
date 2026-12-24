import { loadLiteRt, loadAndCompile, Tensor, type CompiledModel } from '@litertjs/core'
import { reconstruct, type Measurement } from './dense'

let model: CompiledModel
let template: Float32Array
let fields: Float32Array[]
const frames: Measurement[] = []
self.onmessage = async ({ data }) => {
  try {
    if (data.type === 'init') {
      template = data.template
      fields = data.fields
      const runtime = new URL('litert_wasm_compat_internal.js', self.location.href)
      await loadLiteRt(runtime.href)
      model = await loadAndCompile(data.url, { accelerator: 'wasm' })
      self.postMessage({ type: 'ready' })
      return
    }
    const { rgb, expression, focal, cx, cy } = data
    const input = new Tensor(rgb, [1, 448, 448, 3])
    try {
      const results = await model.run(input)
      try {
        const xy = results[0].toTypedArray().slice() as Float32Array
        const variance = results[1].toTypedArray().slice() as Float32Array
        if (xy.length !== 1458 || variance.length !== 729) throw new Error('Unexpected GLR outputs')
        frames.push({ xy, variance, expression, focal, cx, cy })
      } finally {
        results.forEach((t) => t.delete())
      }
    } finally {
      input.delete()
    }
    try {
      const { face, pose, angles } = reconstruct(template, fields, frames)
      // Keep the previous good scan if the pose estimate contradicts the
      // requested angle. The person can retry without restarting the camera.
      if (
        Math.abs(angles[0]) > 0.33 ||
        angles.slice(1).some((a) => Math.abs(a) < 0.2 || Math.abs(a) > 0.93) ||
        (angles.length === 3 && angles[1] * angles[2] >= 0)
      )
        throw new Error('angle')
      self.postMessage({ type: 'fit', count: frames.length, face, pose })
    } catch {
      frames.pop()
      self.postMessage({ type: 'retry' })
    }
  } catch (error) {
    console.error('GLR', error)
    self.postMessage({ type: 'error' })
  }
}
