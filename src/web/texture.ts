import material from './data/dense.json'
import { camera } from './geometry'
import type { Head } from '../mesh'
import type { NormalizedLandmark } from '@mediapipe/tasks-vision'

// Copy only the framed square into memory. Both GLR and the texture use the
// same mirrored camera frame to avoid jitter, asynchronous poses and left/right swaps.
export function crop(video: HTMLVideoElement, points: NormalizedLandmark[], expression: Float32Array) {
  const w = video.videoWidth,
    h = video.videoHeight
  const xs = points.map((p) => (1 - p.x) * w),
    ys = points.map((p) => p.y * h)
  const left = Math.min(...xs),
    right = Math.max(...xs),
    top = Math.min(...ys),
    bottom = Math.max(...ys)
  const size = Math.max(right - left, bottom - top) * 1.57
  const centerX = (left + right) / 2,
    centerY = (top + bottom) / 2 - size * 0.045
  const scale = 448 / size
  const source = document.createElement('canvas')
  source.width = source.height = 448
  const context = source.getContext('2d', { willReadFrequently: true })!
  context.translate(448, 0)
  context.scale(-1, 1)
  context.drawImage(video, w - centerX - size / 2, centerY - size / 2, size, size, 0, 0, 448, 448)
  const pixels = context.getImageData(0, 0, 448, 448).data
  const rgb = new Uint8Array(448 * 448 * 3)
  for (let i = 0, j = 0; i < pixels.length; i += 4) {
    rgb[j++] = pixels[i]
    rgb[j++] = pixels[i + 1]
    rgb[j++] = pixels[i + 2]
  }
  const focal = Math.hypot(w, h) * 0.866 * scale
  const cx = 224 + (w / 2 - centerX) * scale,
    cy = 224 + (h / 2 - centerY) * scale
  return { source, rgb, expression, focal, cx, cy }
}

export function texture(head: Head, face: Float32Array, pose: Float64Array, frame: ReturnType<typeof crop>) {
  const project = camera(pose, frame.focal, frame.cx, frame.cy)
  const posed = face.map((v, i) => v + frame.expression[i])
  const uv = new Float32Array(posed.length)
  const cheeks: number[][] = [[], [], []]
  const clip = (v: number) => Math.max(0, Math.min(1, v))
  for (let i = 0; i < posed.length; i += 3) {
    const [px, py] = project(posed, i)
    const u = px / 448,
      v = py / 448
    const x = Math.abs(head.template[i]),
      y = head.template[i + 1],
      z = head.template[i + 2]
    // Fade before the hairline, ears, neck and canvas boundaries.
    const region = Math.min((y - 183) / 19, (363 - y - 0.006 * x * x) / 24, (z - 66) / 40, (71 - x) / 20)
    const core = z > 101 && x < 45 && y > 209 && y < 322
    const amount = clip(Math.min(core ? 1 : region, Math.min(u, 1 - u, v, 1 - v) * 18))
    uv[i] = clip(u)
    uv[i + 1] = clip(v)
    uv[i + 2] = amount * amount * (3 - 2 * amount)
    if (x > 25 && x < 47 && y > 252 && y < 286 && amount > 0.8) {
      const offset = (Math.floor(py) * 448 + Math.floor(px)) * 3
      cheeks.forEach((channel, j) => channel.push(frame.rgb[offset + j]))
    }
  }
  // Negative mask values select oral materials in the live shader.
  for (const [a, b] of material.soft) for (let i = a; i < b; i++) uv[3 * i + 2] = -1
  for (const [a, b] of material.teeth) for (let i = a; i < b; i++) uv[3 * i + 2] = -2
  const skin = Float32Array.from(
    cheeks.map((values, i) => {
      values.sort((a, b) => a - b)
      return (values[values.length >> 1] ?? [182, 140, 117][i]) / 255
    }),
  )
  return { uv, skin, source: frame.source }
}
