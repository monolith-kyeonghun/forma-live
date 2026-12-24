import { camera, solve } from './geometry'
import { components, type Head } from '../mesh'
import { basis } from './engine'
import type { NormalizedLandmark } from '@mediapipe/tasks-vision'
import shapeUrl from './data/shape.bin?url'
import rig from './data/rig.json'

// Corresponding MediaPipe points, in GNM HEAD_SPARSE_68 order. The jaw
// silhouette is less reliable off-axis, so it receives a lower weight.
const handles = [
  234, 93, 132, 58, 172, 136, 149, 176, 152, 400, 378, 365, 397, 288, 361, 323, 454, 46, 53, 105, 66, 55, 285,
  296, 334, 283, 276, 168, 197, 5, 1, 98, 97, 2, 326, 327, 33, 160, 158, 133, 153, 144, 362, 385, 387, 263,
  373, 380, 61, 40, 37, 0, 267, 270, 291, 321, 314, 17, 84, 91, 78, 81, 13, 311, 308, 402, 14, 178,
]
const clamp = (n: number, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, n))
const badFace = '얼굴을 카메라 가까이 두고 정면을 봐 주세요.'
function landmarks(points: Float32Array) {
  const result = new Float64Array(handles.length * 3)
  rig.indices.forEach((triangle, i) => {
    triangle.forEach((v, j) => {
      for (let k = 0; k < 3; k++) result[i * 3 + k] += points[v * 3 + k] * rig.weights[i][j]
    })
  })
  return result
}

function fit(
  template: Float32Array,
  expression: Float32Array,
  fields: Float32Array[],
  target: number[][],
  focal: number,
) {
  const posed = template.map((v, i) => v + expression[i])
  const base = landmarks(posed)
  const modes = fields.map(landmarks)
  const dx = target[45][0] - target[36][0],
    dy = target[45][1] - target[36][1]
  const scale = Math.hypot(dx, dy) / 88
  if (scale < 0.25) throw new Error(badFace)
  const p = new Float64Array(6 + modes.length)
  p.set([0, 0, -Math.atan2(dy, dx), Math.log(scale), target[30][0], target[30][1]])
  const n = p.length
  for (let step = 0; step < 8; step++) {
    const xyz = base.slice()
    modes.forEach((mode, k) => {
      for (let i = 0; i < xyz.length; i++) xyz[i] += p[k + 6] * mode[i]
    })
    const project = camera(p, focal)
    const poseDerivatives = Array.from({ length: 6 }, (_, i) => {
      const next = p.slice()
      next[i] += 1e-4
      return camera(next, focal)
    })
    const a = Array.from({ length: n }, () => new Float64Array(n))
    const b = new Float64Array(n)
    const rows = [new Float64Array(n), new Float64Array(n)]
    let error = 0
    for (let h = 0; h < handles.length; h++) {
      const i = h * 3,
        pred = project(xyz, i)
      const diff = [target[h][0] - pred[0], target[h][1] - pred[1]]
      const length = Math.hypot(...diff) / scale
      error += length
      const sigma = h < 17 ? 3.6 : h < 27 ? 4 : h < 36 ? 1.85 : h < 48 ? 1.25 : 1.65
      const w = 1 / (scale * scale * sigma * sigma * Math.hypot(1, length / (3 * sigma)))
      poseDerivatives.forEach((projectNext, j) => {
        const next = projectNext(xyz, i)
        for (let c = 0; c < 2; c++) rows[c][j] = (next[c] - pred[c]) * 1e4
      })
      const deriv = [0, 1, 2].map((k) => {
        xyz[i + k] += 0.001
        const next = project(xyz, i)
        xyz[i + k] -= 0.001
        return next.map((v, c) => (v - pred[c]) * 1000)
      })
      for (let c = 0; c < 2; c++) {
        const row = rows[c]
        for (let j = 0; j < modes.length; j++) {
          const m = modes[j]
          row[6 + j] = m[i] * deriv[0][c] + m[i + 1] * deriv[1][c] + m[i + 2] * deriv[2][c]
        }
        for (let j = 0; j < n; j++) {
          const q = row[j] * w
          b[j] += q * diff[c]
          for (let k = 0; k <= j; k++) a[j][k] += q * row[k]
        }
      }
    }
    if (step === 7 && !(error / handles.length < 9)) throw new Error('잠시 정면을 봐 주세요.')
    for (let j = 0; j < n; j++) {
      const prior = j < 6 ? 0 : step < 2 ? 4 : 1.1
      a[j][j] += prior + 1e-6
      b[j] -= prior * p[j]
    }
    const delta = solve(a, b)
    for (let j = 0; j < n; j++) p[j] += j < 4 ? clamp(delta[j], -0.35, 0.35) : delta[j]
    for (let j = 6; j < n; j++) p[j] = clamp(p[j], -3, 3)
  }
  if (!p.every(Number.isFinite) || Math.abs(p[1]) > 1.02 || Math.abs(p[0]) > 0.85) throw new Error(badFace)
  const face = template.slice()
  fields.forEach((field, j) => {
    for (let k = 0; k < components; k++) face[k] += field[k] * p[j + 6]
  })
  return face
}

// Horizontal reflection must also swap the anatomical landmarks in each
// eye and lip contour. Otherwise the solver interprets a selfie as a back view.
const mirror = [
  16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17, 27, 28,
  29, 30, 35, 34, 33, 32, 31, 45, 44, 43, 42, 47, 46, 39, 38, 37, 36, 41, 40, 54, 53, 52, 51, 50, 49, 48, 59,
  58, 57, 56, 55, 64, 63, 62, 61, 60, 67, 66, 65,
]
let shapes: Promise<Float32Array[]> | undefined
export function shapeFields() {
  return (shapes ??= basis(shapeUrl, rig.shape).catch((error) => {
    shapes = undefined
    throw error
  }))
}
export async function loadFit() {
  const identity = await shapeFields()
  return (head: Head, motion: Float32Array, points: NormalizedLandmark[], width: number, height: number) => {
    const target = mirror.map((index) => {
      const pt = points[handles[index]]
      return [(1 - pt.x) * width, pt.y * height]
    })
    return fit(head.template, motion, identity, target, Math.max(width, height) * 1.28)
  }
}
