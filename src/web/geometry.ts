import { Euler, Matrix4 } from 'three'

// Solve the regularized normal equations in place by Cholesky factorization.
export function solve(a: Float64Array[], b: Float64Array) {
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
export function camera(p: Float64Array, focal: number, cx = p[4], cy = p[5]) {
  const r = new Matrix4().makeRotationFromEuler(new Euler(p[0], p[1], p[2], 'ZXY')).elements
  const distance = focal / Math.exp(p[3])
  const tx = ((p[4] - cx) * distance) / focal,
    ty = ((p[5] - cy) * distance) / focal
  return (a: Float32Array | Float64Array, i: number) => {
    const x = a[i],
      y = a[i + 1] - 270,
      z = a[i + 2] - 110
    const u = r[0] * x + r[4] * y + r[8] * z,
      v = r[1] * x + r[5] * y + r[9] * z
    const d = distance - r[2] * x - r[6] * y - r[10] * z
    const s = focal / d
    return [cx + (tx + u) * s, cy + (ty - v) * s]
  }
}
