import { Matrix4, Quaternion } from 'three'
import { components } from '../mesh'
import type { View } from '../view'

export function setupCamera(view: View, message: (text: string) => void) {
  const button = document.querySelector<HTMLButtonElement>('#camera')!
  const preview = document.querySelector<HTMLButtonElement>('#preview')!
  const video = preview.querySelector('video')!
  const status = preview.querySelector('span')!

  let current: AbortController | undefined
  let frame = 0
  const motion = new Float32Array(components)
  const smooth = new Float32Array(components)
  const orientation = new Quaternion()
  const target = new Quaternion()
  const matrix = new Matrix4()
  const mirror = new Matrix4().makeScale(-1, 1, 1)
  const label = button.querySelector('span')!

  function stop() {
    if (!current) return
    current.abort()
    current = undefined
    cancelAnimationFrame(frame)
    const stream = video.srcObject as MediaStream | null
    stream?.getTracks().forEach((t) => t.stop())
    video.pause()
    video.srcObject = null
    preview.hidden = true
    preview.classList.remove('tracking')
    button.setAttribute('aria-pressed', 'false')
    label.textContent = '카메라'
    button.title = '실시간 카메라 시작'
    smooth.fill(0)
    orientation.identity()
    view.track()
  }

  async function start() {
    if (!navigator.mediaDevices?.getUserMedia) {
      message('카메라를 사용할 수 없습니다. Safari나 Chrome에서 HTTPS 주소를 직접 열어 주세요.')
      return
    }
    current = new AbortController()
    const { signal } = current
    button.setAttribute('aria-pressed', 'true')
    button.title = '카메라 끄기'
    label.textContent = '종료'
    preview.hidden = false
    status.textContent = '권한 대기'
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: 'user', width: { ideal: 640 }, height: { ideal: 480 } },
        audio: false,
      })
      if (signal.aborted) {
        stream.getTracks().forEach((t) => t.stop())
        return
      }
      stream.getVideoTracks()[0].addEventListener('ended', stop, { once: true, signal })
      video.srcObject = stream
      status.textContent = '준비 중'
      const [, { engine, animateFace }] = await Promise.all([video.play(), import('./engine')])
      if (signal.aborted) return
      const { detector, fields } = await engine('VIDEO')
      if (signal.aborted) return
      view.reset(0, 0)
      let previous = -1,
        lastTime = -1000
      function tick(time: number) {
        if (signal.aborted) return
        if (video.readyState >= 2 && previous !== video.currentTime && time - lastTime >= 32) {
          try {
            previous = video.currentTime
            const result = detector.detectForVideo(video, performance.now())
            const t = result.facialTransformationMatrixes[0]
            const tracking = !!t && !!result.faceLandmarks.length
            preview.classList.toggle('tracking', tracking)
            const text = tracking ? '실시간' : '얼굴 찾는 중'
            if (status.textContent !== text) status.textContent = text
            if (tracking) {
              animateFace(result, fields, motion, true)
              matrix.fromArray(t.data).premultiply(mirror).multiply(mirror)
              target.setFromRotationMatrix(matrix).normalize()
            } else {
              motion.fill(0)
              target.identity()
            }
            const dt = Math.min(120, time - lastTime) / 1000
            const alpha = 1 - Math.exp(-dt * (tracking ? 35 : 9))
            for (let i = 0; i < components; i++) smooth[i] += (motion[i] - smooth[i]) * alpha
            orientation.slerp(target, 1 - Math.exp(-dt * 18))
            view.track(smooth, orientation)
            lastTime = time
          } catch {
            stop()
            message('카메라 영상을 분석하지 못했습니다. 카메라를 다시 켜 주세요.')
            return
          }
        }
        frame = requestAnimationFrame(tick)
      }
      frame = requestAnimationFrame(tick)
    } catch (error) {
      if (signal.aborted) return
      stop()
      if (error instanceof DOMException && error.name === 'NotAllowedError')
        message('카메라 접근이 차단됐습니다. 브라우저의 웹사이트 설정에서 카메라를 허용해 주세요.')
      else if (error instanceof Error && error.message.startsWith('얼굴 분석')) message(error.message)
      else message('카메라를 열 수 없습니다. 다른 앱의 카메라 사용을 확인해 주세요.')
    }
  }
  button.onclick = () => (current ? stop() : void start())
  button.hidden = false
  preview.onclick = stop
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stop()
  })
  window.addEventListener('pagehide', stop)
  return stop
}
