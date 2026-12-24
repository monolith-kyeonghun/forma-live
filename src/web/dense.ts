import { camera, solve } from './geometry'
import mesh from './data/dense.json'

export interface Measurement {
  xy: Float32Array
  variance: Float32Array
  expression: Float32Array
  focal: number
  cx: number
  cy: number
}

const ids = mesh.vertices
const count = ids.length
function sample(data: Float32Array) {
  const values = new Float64Array(count * 3)
  for (let i = 0; i < count; i++) {
    for (let k = 0; k < 3; k++) values[3 * i + k] = data[3 * ids[i] + k]
  }
  return values
}

// Solve all photos against a single neutral identity. Every photo has its
// own expression, pose and camera crop. Uncertain GLR points contribute less.
export function reconstruct(template: Float32Array, fields: Float32Array[], observations: Measurement[]) {
  const base = sample(template),
    modes = fields.map(sample)
  const n = modes.length + 6 * observations.length
  const p = new Float64Array(n)
  const nearest = (x: number, y: number, z: number) => {
    let best = Infinity,
      index = 0
    ids.forEach((_, i) => {
      const d = (base[i * 3] - x) ** 2 + (base[i * 3 + 1] - y) ** 2 + (base[i * 3 + 2] - z) ** 2
      if (d < best) {
        best = d
        index = i
      }
    })
    return index
  }
  const l = nearest(-44, 300, 106),
    r = nearest(44, 300, 106),
    tip = nearest(0, 268, 146)
  const views = observations.map((obs, v) => {
    const { xy, variance, focal, cx, cy } = obs
    const target = new Float64Array(count * 2)
    const sigma = new Float64Array(count)
    mesh.rows.forEach((index, i) => {
      target[2 * i] = xy[2 * index]
      target[2 * i + 1] = xy[2 * index + 1]
      sigma[i] = Math.sqrt(Math.max(0, variance[index]))
    })
    const dx = target[r * 2] - target[l * 2],
      dy = target[r * 2 + 1] - target[l * 2 + 1]
    const scale = Math.hypot(dx, dy) / (base[r * 3] - base[l * 3])
    if (!(scale > 0.45 && scale < 5) || sigma.filter((s) => s < 7).length < 140) throw new Error('quality')
    const offset = modes.length + 6 * v
    const pose = p.subarray(offset, offset + 6)
    pose.set([0, 0, -Math.atan2(dy, dx), Math.log(scale), target[2 * tip], target[2 * tip + 1]])
    const posed = sample(obs.expression).map((a, i) => a + base[i])
    return { posed, target, sigma, scale, offset, pose, project: (q = pose) => camera(q, focal, cx, cy) }
  })
  const jac = [new Float64Array(n), new Float64Array(n)]
  for (let step = 0; step < 8; step++) {
    const a = Array.from({ length: n }, () => new Float64Array(n))
    const rhs = new Float64Array(n)
    for (const { pose, offset, posed, target, sigma, scale, project } of views) {
      const xyz = posed.slice()
      modes.forEach((m, j) => {
        for (let i = 0; i < xyz.length; i++) xyz[i] += p[j] * m[i]
      })
      const poseStep = Array.from({ length: 6 }, (_, j) => {
        const q = pose.slice()
        q[j] += 1e-4
        return project(q)
      })
      const evaluate = project()
      let error = 0,
        used = 0
      jac.forEach((row) => row.fill(0))
      for (let h = 0; h < count; h++) {
        if (!(sigma[h] < 16)) continue
        const i = 3 * h
        const prediction = evaluate(xyz, i)
        const dx = target[h * 2] - prediction[0],
          dy = target[h * 2 + 1] - prediction[1]
        const residual = Math.hypot(dx, dy)
        const noise = Math.hypot(sigma[h], 0.7 * scale)
        const weight = 1 / (noise * noise * Math.hypot(1, residual / ((step < 2 ? 8 : 3) * noise)))
        if (sigma[h] < 7) {
          error += Math.min(residual / scale, 20)
          used++
        }
        for (let j = 0; j < 6; j++) {
          const next = poseStep[j](xyz, i)
          for (let c = 0; c < 2; c++) jac[c][offset + j] = (next[c] - prediction[c]) * 1e4
        }
        const deriv = [0, 1, 2].map((k) => {
          xyz[i + k] += 0.001
          const next = evaluate(xyz, i)
          xyz[i + k] -= 0.001
          return next.map((v, c) => (v - prediction[c]) * 1000)
        })
        for (let c = 0; c < 2; c++) {
          const row = jac[c]
          for (let j = 0; j < modes.length; j++) {
            const m = modes[j]
            row[j] = m[i] * deriv[0][c] + m[i + 1] * deriv[1][c] + m[i + 2] * deriv[2][c]
          }
          for (let j = 0; j <= offset + 5; j++) {
            const f = weight * row[j]
            if (!f) continue
            rhs[j] += f * (c ? dy : dx)
            for (let k = 0; k <= j; k++) a[j][k] += f * row[k]
          }
        }
      }
      if (step === 7 && !(used >= 140 && error / used < 6)) throw new Error('residual')
    }
    for (let j = 0; j < n; j++) {
      const prior = j < modes.length ? (step < 2 ? 6 : 1.2) : 0
      a[j][j] += prior + 1e-6
      rhs[j] -= prior * p[j]
    }
    const delta = solve(a, rhs)
    for (let j = 0; j < n; j++) {
      const limit = j < modes.length ? 2 : (j - modes.length) % 6 < 4 ? 0.35 : 120
      p[j] += Math.max(-limit, Math.min(limit, delta[j]))
      if (j < modes.length) p[j] = Math.max(-3, Math.min(3, p[j]))
    }
  }
  if (!p.every(Number.isFinite)) throw new Error('unstable')
  const face = template.slice()
  fields.forEach((field, j) => {
    for (let i = 0; i < face.length; i++) face[i] += field[i] * p[j]
  })
  return { face, pose: views[0].pose.slice(), angles: views.map((view) => view.pose[1]) }
}
