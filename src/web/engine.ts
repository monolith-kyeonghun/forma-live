import { FaceLandmarker, FilesetResolver, type FaceLandmarkerResult } from '@mediapipe/tasks-vision'
import wasmLoader from '@mediapipe/tasks-vision/vision_wasm_internal.js?url'
import wasmBinary from '@mediapipe/tasks-vision/vision_wasm_internal.wasm?url'
import plainLoader from '@mediapipe/tasks-vision/vision_wasm_nosimd_internal.js?url'
import plainBinary from '@mediapipe/tasks-vision/vision_wasm_nosimd_internal.wasm?url'
import model from './data/face_landmarker.task?url'
import motion from './data/motion.bin?url'
import rig from './data/rig.json'
import { components } from '../mesh'

export async function basis(url: string, scales: number[]) {
  const response = await fetch(url)
  if (!response.ok) throw new Error('모델을 불러오지 못했습니다. 네트워크를 확인해 주세요.')
  const bytes = new Int8Array(await response.arrayBuffer())
  if (bytes.length !== scales.length * components)
    throw new Error('모델 데이터가 손상됐습니다. 새로고침해 주세요.')
  return scales.map((scale, index) => {
    const field = new Float32Array(components)
    const start = index * components
    for (let i = 0; i < components; i++) field[i] = scale * bytes[start + i]
    return field
  })
}

async function create() {
  const simd = await FilesetResolver.isSimdSupported()
  const [detector, fields] = await Promise.all([
    FaceLandmarker.createFromOptions(
      {
        wasmLoaderPath: simd ? wasmLoader : plainLoader,
        wasmBinaryPath: simd ? wasmBinary : plainBinary,
      },
      {
        baseOptions: { modelAssetPath: model, delegate: 'CPU' },
        outputFaceBlendshapes: true,
        outputFacialTransformationMatrixes: true,
        runningMode: 'VIDEO',
        numFaces: 1,
      },
    ),
    basis(motion, rig.motion),
  ])
  return { detector, fields }
}

let shared: ReturnType<typeof create> | undefined
export async function engine() {
  return (shared ??= create().catch((error) => {
    shared = undefined
    throw error
  }))
}

// Map sides once in selfie space. Keep measured coefficients separate from
// display gain so neither the face fit nor the frozen pose depends on the UI.
export function coefficients(result: FaceLandmarkerResult) {
  const scores: Record<string, number> = {}
  for (const { categoryName, score } of result.faceBlendshapes[0]?.categories ?? []) {
    const key = categoryName.replace(/Left$|Right$/, (side) => (side === 'Left' ? 'Right' : 'Left'))
    scores[key] = score
  }
  return rig.tracking.map((key) => {
    let score = scores[key] ?? 0
    if (score < 0.015) return 0
    if (key === 'mouthClose') score = Math.min(score, (scores.jawOpen ?? 0) * 1.5 + 0.08)
    if (/^eye(Look|Wide|Squint)/.test(key))
      score *= 1 - (scores[key.endsWith('Left') ? 'eyeBlinkLeft' : 'eyeBlinkRight'] ?? 0)
    if (key.startsWith('eyeBlink')) score = Math.min(1, score * 1.25)
    return score
  })
}

export function expression(scores: number[], fields: Float32Array[], out: Float32Array, gain = 1) {
  out.fill(0)
  scores.forEach((value, j) => {
    const weight = Math.min(1, value * gain)
    if (weight < 0.003) return
    const field = fields[j]
    for (let i = 0; i < components; i++) out[i] += weight * field[i]
  })
  return out
}
