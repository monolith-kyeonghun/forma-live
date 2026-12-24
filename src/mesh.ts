import schema from './mesh.json'

export type Values = Record<string, number>
export const components = schema.points * 3

export class Head {
  template: Float32Array
  quads: Uint16Array
  shades: Uint8Array
  channels = new Map<string, Int16Array>()
  output = new Float32Array(components)
  base: Float32Array
  expression?: Float32Array

  constructor(buffer: ArrayBuffer) {
    this.base = this.template = new Float32Array(buffer, 0, components)
    this.quads = new Uint16Array(buffer, this.template.byteLength, schema.quads * 4)
    const start = this.quads.byteOffset + this.quads.byteLength
    this.shades = new Uint8Array(buffer, start, schema.points)
    if (start + schema.points === buffer.byteLength) return
    const fields = buffer.slice(start + schema.points)
    schema.channels.forEach((name, i) => {
      this.channels.set(name, new Int16Array(fields, i * 2 * components, components))
    })
  }

  setFace(photo?: Float32Array) {
    this.base = photo?.subarray(0, components) ?? this.template
    this.expression = photo?.subarray(components)
  }

  deform(values: Values) {
    const out = this.output
    out.set(this.base)
    for (const [name, amount] of Object.entries(values)) {
      if (!amount) continue
      const channel = name === 'photoExpression' ? this.expression : this.channels.get(name)
      if (!channel) continue
      const scale = amount / (name === 'photoExpression' ? 100 : 3200)
      for (let i = 0; i < components; i++) out[i] += channel[i] * scale
    }
    return out
  }
}

// One Catmull-Clark step. Build topology once, then reuse the same stencils
// for position and occlusion, even when the user replaces the source photo.
export class Surface {
  triangles: Uint32Array
  lines: Uint32Array
  size: number
  private edges: number[] = []
  private degree = new Float32Array(schema.points)
  private border = new Uint8Array(schema.points)
  private faceBase = schema.points
  private edgeBase = schema.points + schema.quads

  constructor(private quads: Uint16Array) {
    const keys = new Map<number, number>()
    const neighbors = new Uint32Array(quads.length)
    for (let i = 0; i < quads.length; i++) {
      const a = quads[i],
        b = quads[(i & ~3) + ((i + 1) % 4)]
      const f = this.faceBase + (i >> 2)
      const key = Math.min(a, b) * schema.points + Math.max(a, b)
      let idx = keys.get(key)
      if (idx === undefined) {
        idx = this.edges.length / 4
        this.edges.push(a, b, f, -1)
        keys.set(key, idx)
      } else {
        this.edges[idx * 4 + 3] = f
      }
      this.degree[a]++
      neighbors[i] = this.edgeBase + idx
    }
    this.size = this.edgeBase + keys.size
    this.lines = new Uint32Array(this.edges.length)
    for (let j = 0; j < this.edges.length; j += 4) {
      const a = this.edges[j],
        b = this.edges[j + 1],
        mid = this.edgeBase + j / 4
      this.lines.set([a, mid, mid, b], j)
      if (this.edges[j + 3] === -1) this.border[a] = this.border[b] = 1
    }
    this.triangles = new Uint32Array(quads.length * 6)
    for (let i = 0; i < quads.length; i++) {
      const p = quads[i],
        f = this.faceBase + (i >> 2)
      this.triangles.set([p, neighbors[i], f, p, f, neighbors[(i & ~3) + ((i + 3) % 4)]], i * 6)
    }
  }

  smooth(input: Float32Array, output: Float32Array = new Float32Array(this.size * 3)) {
    const q = this.quads,
      e = this.edges
    for (let i = 0; i < schema.points; i++) {
      const n = this.degree[i]
      const weight = !n || this.border[i] ? 1 : (n - 2) / n
      for (let c = 0; c < 3; c++) output[i * 3 + c] = input[i * 3 + c] * weight
    }
    for (let i = 0; i < q.length; i += 4) {
      for (let c = 0; c < 3; c++) {
        output[3 * (this.faceBase + i / 4) + c] =
          (input[q[i] * 3 + c] +
            input[q[i + 1] * 3 + c] +
            input[q[i + 2] * 3 + c] +
            input[q[i + 3] * 3 + c]) /
          4
      }
    }
    for (let i = 0; i < e.length; i += 4) {
      const a = e[i],
        b = e[i + 1],
        f = e[i + 2],
        g = e[i + 3]
      for (let c = 0; c < 3; c++) {
        const u = input[a * 3 + c],
          v = input[b * 3 + c]
        const faces = g < 0 ? u + v : output[f * 3 + c] + output[g * 3 + c]
        output[(this.edgeBase + i / 4) * 3 + c] = (u + v + faces) * 0.25
        if (!this.border[a]) output[a * 3 + c] += (v + faces * 0.5) / this.degree[a] ** 2
        if (!this.border[b]) output[b * 3 + c] += (u + faces * 0.5) / this.degree[b] ** 2
      }
    }
    return output
  }
}

// The transparent corneal surface is omitted in the clay view. Keep only
// indexed vertices when exporting, so there are no isolated points in Blender.
export function compact(indices: Uint32Array, points: Float32Array, colors: Float32Array) {
  const remap = new Int32Array(points.length / 3).fill(-1)
  const triangles = new Uint32Array(indices.length)
  let count = 0
  for (let i = 0; i < indices.length; i++) {
    const old = indices[i]
    if (remap[old] < 0) remap[old] = count++
    triangles[i] = remap[old]
  }
  const positions = new Float32Array(count * 3)
  const shades = new Float32Array(count * 3)
  remap.forEach((dest, src) => {
    if (dest < 0) return
    for (let c = 0; c < 3; c++) {
      positions[3 * dest + c] = points[3 * src + c] * 0.001
      shades[3 * dest + c] = colors[3 * src + c]
    }
  })
  return { triangles, positions, shades }
}
