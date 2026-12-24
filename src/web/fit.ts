import { Euler, Matrix4 } from 'three'
import { components, type Head } from '../mesh'
import { animateFace, basis, engine } from './engine'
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
const badFace = '얼굴을 찾지 못했습니다. 한 사람의 얼굴이 크게 나온 밝은 정면 사진을 사용해 주세요.'
function landmarks(points: Float32Array) {
  const result = new Float64Array(handles.length * 3)
  rig.indices.forEach((triangle, i) => {
    triangle.forEach((v, j) => {
      for (let k = 0; k < 3; k++) result[i * 3 + k] += points[v * 3 + k] * rig.weights[i][j]
    })
  })
  return result
}

// Solve the regularized normal equations in place by Cholesky factorization.
function solve(a: Float64Array[], b: Float64Array) {
  const n = b.length
  for (let i = 0; i < n; i++) {
    for (let j = 0; j <= i; j++) {
      let s = a[i][j]
      for (let k = 0; k < j; k++) s -= a[i][k] * a[j][k]
      a[i][j] = i === j ? Math.sqrt(s) : s / a[j][j]
    }
    for (let j = 0; j < i; j++) b[i] -= a[i][j] * b[j]
    b[i] /= a[i][i]
  }
  for (let i = n - 1; i >= 0; i--) {
    for (let j = i + 1; j < n; j++) b[i] -= a[j][i] * b[j]
    b[i] /= a[i][i]
  }
  return b
}

// Perspective camera looking down -Z, centered near the nose. Scale and
// image-plane translation are fitted alongside roll, pitch and yaw.
function camera(p: Float64Array, focal: number) {
  const r = new Matrix4().makeRotationFromEuler(new Euler(p[0], p[1], p[2], 'ZXY')).elements
  const distance = focal / Math.exp(p[3])
  return (a: Float32Array | Float64Array, i: number) => {
    const x = a[i],
      y = a[i + 1] - 270,
      z = a[i + 2] - 110
    const u = r[0] * x + r[4] * y + r[8] * z,
      v = r[1] * x + r[5] * y + r[9] * z
    const d = distance - r[2] * x - r[6] * y - r[10] * z
    const s = focal / d
    return [p[4] + u * s, p[5] - v * s]
  }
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
    if (step === 7 && !(error / handles.length < 9))
      throw new Error('얼굴 각도가 너무 크거나 가려져 있습니다. 정면 사진을 선택해 주세요.')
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
  const project = camera(p, focal)
  for (let i = 0; i < components; i++) posed[i] = face[i] + expression[i]
  return { face, posed, project }
}

function projection(template: Float32Array, result: ReturnType<typeof fit>, canvas: HTMLCanvasElement) {
  const { width, height } = canvas
  const data = canvas.getContext('2d')!.getImageData(0, 0, width, height).data
  const uv = new Float32Array(components + 3)
  const samples: number[][] = [[], [], []]
  for (let i = 0; i < components; i += 3) {
    const [px, py] = result.project(result.posed, i)
    const u = px / width,
      v = py / height
    const x = Math.abs(template[i]),
      y = template[i + 1],
      z = template[i + 2]
    const region = Math.min((y - 182) / 16, (360 - y - 0.007 * x * x) / 31, (z - 63) / 43, (71 - x) / 23)
    const center = z > 105 && y > 205 && y < 322 && x < 43
    const alpha = clamp(Math.min(center ? 1 : region, Math.min(u, 1 - u, v, 1 - v) * 22))
    uv[i] = clamp(u)
    uv[i + 1] = clamp(v)
    uv[i + 2] = alpha * alpha * (3 - 2 * alpha)
    if (x > 23 && x < 48 && y > 249 && y < 288 && alpha > 0.7) {
      const sample = (Math.floor(py) * width + Math.floor(px)) * 4
      samples.forEach((channel, c) => channel.push(data[sample + c]))
    }
  }
  samples.forEach((channel, c) => {
    channel.sort((a, b) => a - b)
    uv[components + c] = (channel[channel.length >> 1] ?? [179, 138, 117][c]) / 255
  })
  return uv
}

let shapes: Promise<Float32Array[]> | undefined
export async function fromPhoto(file: Blob, head: Head) {
  const input = new Image()
  input.src = URL.createObjectURL(file)
  const canvas = document.createElement('canvas')
  try {
    await input.decode()
    if (input.naturalWidth * input.naturalHeight > 55e6) throw new Error()
    const ratio = Math.min(1, 1440 / Math.max(input.naturalWidth, input.naturalHeight))
    canvas.width = Math.round(input.naturalWidth * ratio)
    canvas.height = Math.round(input.naturalHeight * ratio)
    canvas.getContext('2d')!.drawImage(input, 0, 0, canvas.width, canvas.height)
  } catch {
    throw new Error('사진을 읽을 수 없습니다. 5,500만 화소 이하의 JPG나 PNG를 선택해 주세요.')
  } finally {
    URL.revokeObjectURL(input.src)
    input.removeAttribute('src')
  }
  const [{ detector, fields }, identity] = await Promise.all([
    engine('IMAGE'),
    (shapes ??= basis(shapeUrl, rig.shape).catch((err) => {
      shapes = undefined
      throw err
    })),
  ])
  const detection = detector.detect(canvas)
  const points = detection.faceLandmarks[0]
  if (!points) throw new Error(badFace)
  const expression = new Float32Array(components)
  animateFace(detection, fields, expression)
  const target = handles.map((i) => [points[i].x * canvas.width, points[i].y * canvas.height])
  const result = fit(
    head.template,
    expression,
    identity,
    target,
    Math.max(canvas.width, canvas.height) * 1.28,
  )
  const data = new Float32Array(components * 3 + 3)
  data.set(result.face)
  data.set(expression, components)
  data.set(projection(head.template, result, canvas), components * 2)
  const jpeg = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.95))
  if (!jpeg) throw new Error('사진을 처리할 수 없습니다. 더 작은 사진을 선택해 주세요.')
  return { data, jpeg }
}
