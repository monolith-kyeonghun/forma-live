import modelUrl from './data/glr-head-v4.tflite?url'
import type { NormalizedLandmark } from '@mediapipe/tasks-vision'
import type { Head } from '../mesh'
import { crop, texture } from './texture'

interface Callbacks {
  hint: (text: string) => void
  apply: (face: Float32Array, look: ReturnType<typeof texture>, count: number) => void
  done: (text: string) => void
}

export function scan(head: Head, video: HTMLVideoElement, events: Callbacks) {
  const worker = new Worker(new URL('./refine.worker.ts', import.meta.url))
  let count = 0,
    pending = true,
    closed = false,
    stable = 0,
    firstSide = 0
  let front: ReturnType<typeof crop> | undefined
  let lastYaw = 0
  let warningUntil = 0
  const timeout = window.setTimeout(
    () => finish('모델 로딩이 지연됩니다. 네트워크를 확인하고 다시 시도해 주세요.'),
    90000,
  )
  function close() {
    closed = true
    clearTimeout(timeout)
    worker.terminate()
    front = undefined
  }
  function finish(text: string) {
    if (closed) return
    close()
    events.done(text)
  }
  function error() {
    finish('정밀 맞춤을 실행할 수 없습니다. 현재 얼굴로 계속합니다.')
  }
  worker.onerror = error
  worker.onmessage = ({ data }) => {
    if (closed) return
    clearTimeout(timeout)
    pending = false
    stable = 0
    if (data.type === 'error') return error()
    if (data.type === 'retry') {
      warningUntil = performance.now() + 1500
      events.hint('얼굴을 가리지 않고 조금 더 밝은 곳에서 다시 시도해 주세요.')
      return
    }
    if (data.type === 'fit' && front) {
      count = data.count
      if (count === 2) firstSide = Math.sign(lastYaw)
      events.apply(data.face, texture(head, data.face, data.pose, front), count)
      if (count === 3) finish('세 방향으로 얼굴을 맞췄습니다.')
    }
  }
  events.hint('정밀 모델 준비 중 · 첫 실행 시 약 45MB')
  import('./fit')
    .then((module) => module.shapeFields())
    .then((fields) => {
      if (!closed)
        worker.postMessage({
          type: 'init',
          template: head.template,
          fields,
          url: new URL(modelUrl, document.baseURI).href,
        })
    })
    .catch(error)

  function update(
    points: NormalizedLandmark[] | undefined,
    rotation: number[],
    motion: () => Float32Array,
    blink: number,
  ) {
    if (closed || pending || performance.now() < warningUntil) return
    if (!points) {
      stable = 0
      events.hint('화면 중앙에 얼굴을 비춰 주세요.')
      return
    }
    const yaw = Math.atan2(rotation[8], rotation[10])
    const straight = Math.abs(rotation[9]) < 0.3 && Math.abs(rotation[1]) < 0.29
    const side = Math.abs(yaw) > 0.295 && Math.abs(yaw) < 0.63
    const ready = count === 0 ? Math.abs(yaw) < 0.19 : side && (count === 1 || Math.sign(yaw) !== firstSide)
    const near = Math.abs(points[33].x - points[263].x) > 0.126
    const step = [
      '정면을 보고 입을 편하게 다물어 주세요.',
      '고개를 한쪽으로 약 25° 돌려 주세요.',
      '반대쪽으로 약 25° 돌려 주세요.',
    ][count]
    const steady = Math.abs(yaw - lastYaw) < 0.055
    lastYaw = yaw
    if (!ready || !straight || !near || blink > 0.48 || !steady) {
      stable = 0
      events.hint(count + 1 + '/3  ' + (!near ? '조금 더 가까이 와 주세요.' : step))
      return
    }
    events.hint(count + 1 + '/3  잠시 그대로 계세요.')
    if (++stable < 5) return
    const image = crop(video, points, motion())
    if (count === 0) front = image
    const { source, ...data } = image
    worker.postMessage(data)
    pending = true
    events.hint(count + 1 + '/3  얼굴형을 계산하고 있습니다.')
  }
  return {
    update,
    close,
    accept: () => finish(count ? '현재까지 맞춘 얼굴을 적용했습니다.' : '정밀 맞춤을 취소했습니다.'),
  }
}
