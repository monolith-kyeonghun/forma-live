import { scan } from './scan'
import { Matrix4, Quaternion } from 'three'
import {
  createIcons,
  Ellipsis,
  CircleHelp,
  Crosshair,
  Globe,
  Eye,
  EyeOff,
  ScanFace,
  Palette,
  LockKeyhole,
  Video,
  Pause,
  Square,
} from 'lucide'
import { Head, components } from '../mesh'
import { View } from '../view'
import type { loadFit } from './fit'

createIcons({
  icons: {
    Ellipsis,
    CircleHelp,
    Crosshair,
    Globe,
    Eye,
    EyeOff,
    ScanFace,
    Palette,
    LockKeyhole,
    Video,
    Pause,
    Square,
  },
})
const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T
const input = (id: string) => $<HTMLInputElement>(id)
const button = (id: string) => $<HTMLButtonElement>(id)
const video = document.querySelector('video')!
const camera = button('camera'),
  freeze = button('freeze'),
  stop = button('stop')
const match = input('match'),
  follow = input('follow'),
  preview = input('show-preview'),
  strength = input('strength')
const status = $('status')
const menu = $('menu')
const pressed = (id: string, on: boolean) => $(id).setAttribute('aria-pressed', String(on))
const title = (el: HTMLElement, text: string) => {
  if (el.textContent !== text) el.textContent = text
}
function hint(text = '') {
  title($('hint'), text)
  $('hint').hidden = !text
}

type Mode = 'idle' | 'loading' | 'search' | 'live' | 'frozen'
type Tracker = typeof import('./engine')
type Solver = Awaited<ReturnType<typeof loadFit>>
function setup(head: Head, view: View) {
  let mode: Mode = 'idle'
  let session: AbortController | undefined
  let frame = 0
  let api: Tracker | undefined
  let fields: Float32Array[] = []
  let scores: number[] = []
  const motion = new Float32Array(components)
  const estimateMotion = new Float32Array(components)
  const orientation = new Quaternion()
  const target = new Quaternion()
  const reference = new Quaternion()
  let centered = false
  const matrix = new Matrix4()
  const mirror = new Matrix4().makeScale(-1, 1, 1)
  let face: Float32Array | undefined
  let solver: Solver | undefined
  let refining: ReturnType<typeof scan> | undefined
  const precise = button('precision')
  const intro = $<HTMLDialogElement>('intro')
  const natural = button('natural')
  let hasTexture = false,
    naturalOn = false,
    refined = 0
  let messageUntil = 0
  function updateActions() {
    const active = mode === 'live' && match.checked && !!face
    precise.hidden = !refining && !active
    $('rematch').hidden = mode !== 'live' || !match.checked || (!face && !fittingFailed) || !!refining
    natural.hidden = !hasTexture || !match.checked || !!refining
    precise.classList.toggle('scanning', !!refining)
    if (!refining) title(precise.querySelector('span')!, refined ? '다시 정밀 맞춤' : '정밀 맞춤')
  }
  function cancelScan() {
    refining?.close()
    refining = undefined
    intro.close()
    messageUntil = 0
    hint()
    updateActions()
  }
  function clearLook() {
    cancelScan()
    refined = 0
    hasTexture = naturalOn = false
    view.setProjection()
    finish()
  }
  let fittingFailed = false
  let stable = 0,
    samples = 0,
    missing = 0
  const sum = new Float32Array(components)

  function render() {
    if (api && scores.length) {
      api.expression(scores, fields, motion, strength.valueAsNumber / 100)
      view.track(motion, follow.checked ? orientation : undefined)
    } else view.track()
  }
  function showFace() {
    const useFace = match.checked && !!face
    head.setFace(useFace ? face : undefined)
    title($('name'), useFace ? (refined ? '정밀 맞춤 · ' + refined + '방향' : '내 얼굴 맞춤') : 'GNM Head')
    updateActions()
    render()
  }
  function clearMeasurements() {
    stable = samples = 0
    sum.fill(0)
  }
  function center() {
    centered = false
    orientation.identity()
    view.reset(0, 0)
    render()
  }
  function showPreview() {
    $('preview').hidden = !video.srcObject
    // Keep the playing video in the layout for inline playback on iOS.
    $('preview').classList.toggle('concealed', !preview.checked)
    $('hide').hidden = !video.srcObject
    pressed('hide', preview.checked)
  }
  function state(next: Mode, label?: string) {
    mode = next
    const live = mode === 'live',
      running = live || mode === 'search',
      frozen = mode === 'frozen'
    status.dataset.state = mode
    title(
      status,
      label ??
        { idle: '대기 중', loading: '준비 중', search: '얼굴 찾는 중', live: '실시간', frozen: '정지 화면' }[
          mode
        ],
    )
    camera.disabled = false
    camera.hidden = running || mode === 'loading'
    title(camera.querySelector('span')!, frozen ? '다시 시작' : '카메라 시작')
    freeze.hidden = !running
    freeze.disabled = !live
    stop.hidden = mode === 'idle'
    title(stop.querySelector('span')!, frozen ? '초기화' : mode === 'loading' ? '취소' : '종료')
    updateActions()
    showPreview()
  }

  function end(keep = false) {
    cancelScan()
    session?.abort()
    session = undefined
    cancelAnimationFrame(frame)
    const stream = video.srcObject as MediaStream | null
    stream?.getTracks().forEach((track) => track.stop())
    video.pause()
    video.srcObject = null
    clearMeasurements()
    missing = 0
    estimateMotion.fill(0)
    hint()
    if (keep) {
      state('frozen')
      return
    }
    clearLook()
    scores = []
    face = undefined
    motion.fill(0)
    centered = false
    orientation.identity()
    state('idle')
    showFace()
    view.reset(0, 0)
  }

  async function prepareFit(signal: AbortSignal) {
    fittingFailed = false
    try {
      const { loadFit } = await import('./fit')
      if (signal.aborted) return
      const fit = await loadFit()
      if (!signal.aborted) solver = fit
    } catch {
      if (!signal.aborted) {
        fittingFailed = true
        showFace()
      }
    }
  }

  function refit() {
    toggleMenu(false)
    clearLook()
    clearMeasurements()
    face = undefined
    center()
    showFace()
    if (!solver && session) void prepareFit(session.signal)
  }

  async function start() {
    if (session) return
    if (!navigator.mediaDevices?.getUserMedia) {
      hint('Safari 또는 Chrome에서 HTTPS 주소를 직접 열어 주세요.')
      return
    }
    session = new AbortController()
    const { signal } = session
    const wasFrozen = mode === 'frozen'
    state('loading', '권한 확인')
    hint()
    let permission = false
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: {
          facingMode: 'user',
          width: { ideal: 960 },
          height: { ideal: 720 },
          frameRate: { ideal: 30 },
        },
        audio: false,
      })
      if (signal.aborted) {
        stream.getTracks().forEach((t) => t.stop())
        return
      }
      permission = true
      stream.getVideoTracks()[0].addEventListener('ended', () => end(), { once: true, signal })
      video.srcObject = stream
      state('loading', '모델 준비 중')
      hint('잠시 정면을 보고 편안한 표정을 지어 주세요.')
      if (match.checked && !solver) void prepareFit(signal)
      const [, tracking] = await Promise.all([video.play(), import('./engine')])
      if (signal.aborted) return
      const { detector, fields: loaded } = await tracking.engine()
      if (signal.aborted) return
      api = tracking
      fields = loaded
      clearLook()
      scores = []
      face = undefined
      clearMeasurements()
      showFace()
      center()
      state('search')
      hint('화면 중앙에 얼굴을 비춰 주세요.')
      let previous = -1,
        lastTime = -1000
      function tick(time: number) {
        if (signal.aborted) return
        if (video.readyState >= 2 && video.currentTime !== previous && time - lastTime >= 32) {
          try {
            previous = video.currentTime
            const dt = Math.min(0.12, (time - lastTime) / 1000)
            lastTime = time
            const result = detector.detectForVideo(video, performance.now())
            const pose = result.facialTransformationMatrixes[0],
              points = result.faceLandmarks[0]
            if (!pose || !points) {
              missing++
              if (missing > 3) {
                if (mode !== 'search') state('search')
                if (missing > 25) centered = false
                clearMeasurements()
                if (refining) refining.update(undefined, matrix.elements, () => estimateMotion, 0)
                else hint('화면 중앙에 얼굴을 비춰 주세요.')
                orientation.slerp(new Quaternion(), 1 - Math.exp(-dt * 12))
                scores = scores.map((v) => v * Math.exp(-dt * 12))
                render()
              }
            } else {
              missing = 0
              if (mode !== 'live') state('live')
              matrix.fromArray(pose.data).premultiply(mirror).multiply(mirror)
              target.setFromRotationMatrix(matrix).normalize()
              if (!centered) {
                reference.copy(target).invert()
                centered = true
              }
              target.multiply(reference)
              orientation.slerp(target, 1 - Math.exp(-dt * 24))
              const measured = tracking.coefficients(result)
              scores = measured.map((value, i) => value + ((scores[i] ?? value) - value) * Math.exp(-dt * 32))

              if (refining) {
                const blink = Math.max(
                  ...result.faceBlendshapes[0].categories
                    .filter((item) => item.categoryName.startsWith('eyeBlink'))
                    .map((item) => item.score),
                )
                refining.update(
                  points,
                  matrix.elements,
                  () => tracking.expression(measured, fields, new Float32Array(components)),
                  blink,
                )
              } else if (match.checked && !face) {
                // Average three estimates made from separate frames, compensating
                // for expression before solving for the neutral GNM face.
                const frontal = matrix.elements[10] > 0.85 && Math.abs(points[33].x - points[263].x) > 0.105
                if (fittingFailed) {
                  hint('기본 얼굴로 추적 중입니다. 다시 맞춤을 눌러 주세요.')
                } else if (!frontal) {
                  clearMeasurements()
                  hint('얼굴을 조금 더 가까이 두고 정면을 봐 주세요.')
                } else if (!solver) {
                  hint('얼굴형 모델을 불러오고 있습니다.')
                } else {
                  stable++
                  hint('얼굴형을 맞추고 있습니다. 잠시 정면을 봐 주세요.')
                  if (stable >= 5 && (stable - 5) % 4 === 0) {
                    const raw = tracking.expression(measured, fields, estimateMotion)
                    try {
                      const sample = solver(head, raw, points, video.videoWidth, video.videoHeight)
                      for (let i = 0; i < components; i++) sum[i] += sample[i]
                      if (++samples === 3) {
                        face = sum.map((v) => v / 3)
                        clearMeasurements()
                        showFace()
                        hint()
                      }
                    } catch {
                      clearMeasurements()
                      hint('얼굴을 가리지 않고 정면을 봐 주세요.')
                    }
                  }
                }
              } else if (performance.now() > messageUntil) hint()
              render()
            }
          } catch {
            end()
            hint('카메라 영상을 분석하지 못했습니다. 카메라를 다시 켜 주세요.')
            return
          }
        }
        frame = requestAnimationFrame(tick)
      }
      frame = requestAnimationFrame(tick)
    } catch (error) {
      if (signal.aborted) return
      end(wasFrozen)
      if (error instanceof DOMException && error.name === 'NotAllowedError')
        hint('브라우저의 웹사이트 설정에서 카메라 접근을 허용해 주세요.')
      else if (permission) hint('모델을 열지 못했습니다. 인터넷 연결을 확인하고 다시 시도해 주세요.')
      else hint('카메라를 열 수 없습니다. 다른 앱의 카메라 사용을 확인해 주세요.')
    }
  }

  camera.onclick = () => void start()
  freeze.onclick = () => {
    if (mode === 'live') end(true)
  }
  stop.onclick = () => end()
  $('center').onclick = center
  $('viewport').ondblclick = center
  $('rematch').onclick = refit
  precise.onclick = () => {
    if (refining) refining.accept()
    else intro.showModal()
  }
  $('dismiss').onclick = () => intro.close()
  $('begin').onclick = () => {
    intro.close()
    if (!session || !face || refining) return
    title(precise.querySelector('span')!, '취소')
    try {
      refining = scan(head, video, {
        hint,
        apply: (fitted, appearance, count) => {
          face = fitted
          refined = count
          hasTexture = naturalOn = input('use-color').checked
          wire = false
          if (hasTexture) view.setProjection(appearance.uv, appearance.source, appearance.skin)
          else view.setProjection()
          title(precise.querySelector('span')!, '여기까지')
          showFace()
          finish()
        },
        done: (text) => {
          refining = undefined
          updateActions()
          messageUntil = performance.now() + 2400
          hint(text)
        },
      })
      updateActions()
    } catch {
      hint('정밀 맞춤을 사용할 수 없습니다. 브라우저를 새로고침해 주세요.')
      messageUntil = performance.now() + 3000
      updateActions()
    }
  }
  natural.onclick = () => {
    naturalOn = !naturalOn
    wire = false
    finish()
  }
  match.onchange = () => {
    cancelScan()
    finish()
    clearMeasurements()
    if (match.checked && session && !solver) void prepareFit(session.signal)
    showFace()
  }
  follow.onchange = render
  preview.onchange = showPreview
  $('hide').onclick = () => {
    preview.checked = !preview.checked
    showPreview()
  }
  strength.oninput = () => {
    const n = strength.valueAsNumber
    title($('percent'), n + '%')
    strength.setAttribute('aria-valuetext', n + '%')
    strength.style.setProperty('--p', n / 1.5 + '%')
    render()
  }
  strength.dispatchEvent(new Event('input'))
  $('percent').onclick = () => {
    strength.value = '100'
    strength.dispatchEvent(new Event('input'))
  }
  const colors = [...document.querySelectorAll<HTMLButtonElement>('.palette button')]
  let wire = false,
    color = 0
  function finish() {
    const textured = match.checked && hasTexture && naturalOn && !wire
    pressed('natural', textured)
    pressed('wire', wire)
    colors.forEach((b, i) => b.setAttribute('aria-pressed', String(!wire && !textured && color === i)))
    view.setMode(wire ? 'wire' : textured ? 'texture' : 'solid')
    view.setColor(color)
  }
  $('wire').onclick = () => {
    wire = !wire
    finish()
  }
  colors.forEach(
    (b, i) =>
      (b.onclick = () => {
        naturalOn = false
        color = i
        wire = false
        finish()
      }),
  )
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && session) end()
  })
  window.addEventListener('pagehide', () => end())
  state('idle')
  view.reset(12, 2)
}

function toggleMenu(open: boolean) {
  menu.hidden = !open
  $('settings').setAttribute('aria-expanded', String(open))
}
$('settings').onclick = () => toggleMenu(!!menu.hidden)
document.addEventListener('pointerdown', (e) => {
  if (!(e.target as Element).closest('#menu,#settings')) toggleMenu(false)
})
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape') toggleMenu(false)
})
const guide = $<HTMLDialogElement>('guide')
$('help').onclick = () => {
  toggleMenu(false)
  guide.showModal()
}
$('close').onclick = () => guide.close()

async function init() {
  const response = await fetch('./live-head.bin')
  if (!response.ok) throw new Error()
  const head = new Head(await response.arrayBuffer())
  const view = new View($<HTMLCanvasElement>('viewport'), head)
  setup(head, view)
}
init().catch(() => {
  title(status, '다시 시도')
  hint('3D 모델을 열지 못했습니다. WebGL 2 지원과 네트워크 상태를 확인해 주세요.')
  camera.disabled = false
  title(camera.querySelector('span')!, '새로고침')
  camera.onclick = () => location.reload()
})
