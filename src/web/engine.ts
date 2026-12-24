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
        runningMode: 'IMAGE',
        numFaces: 1,
      },
    ),
    basis(motion, rig.motion),
  ])
  return { detector, fields, mode: 'IMAGE' as 'IMAGE' | 'VIDEO' }
}

let shared: ReturnType<typeof create> | undefined
export async function engine(runningMode: 'IMAGE' | 'VIDEO') {
  try {
    const value = await (shared ??= create())
    if (value.mode !== runningMode) {
      await value.detector.setOptions({ runningMode })
      value.mode = runningMode
    }
    return value
  } catch {
    shared = undefined
    throw new Error('얼굴 분석 모델을 열지 못했습니다. 네트워크를 확인하고 새로고침해 주세요.')
  }
}

export function animateFace(
  result: FaceLandmarkerResult,
  fields: Float32Array[],
  out: Float32Array,
  mirror = false,
) {
  const scores: Record<string, number> = {}
  for (const { categoryName, score } of result.faceBlendshapes[0]?.categories ?? []) {
    const key = mirror
      ? categoryName.replace(/Left$|Right$/, (side) => (side === 'Left' ? 'Right' : 'Left'))
      : categoryName
    scores[key] = score
  }
  out.fill(0)
  rig.tracking.forEach((key, j) => {
    let strength = scores[key] ?? 0
    if (strength < 0.015) return
    if (key === 'mouthClose') strength = Math.min(strength, (scores.jawOpen || 0) * 1.5 + 0.08)
    if (/^eye(Look|Wide|Squint)/.test(key))
      strength *= 1 - (scores[key.endsWith('Left') ? 'eyeBlinkLeft' : 'eyeBlinkRight'] ?? 0)
    if (key.startsWith('eyeBlink')) strength = Math.min(1, strength * 1.25)
    const field = fields[j]
    for (let i = 0; i < components; i++) out[i] += strength * field[i]
  })
}
