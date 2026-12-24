import {
  createIcons,
  Undo2,
  Redo2,
  Download,
  Upload,
  Video,
  ChevronDown,
  Image,
  ImagePlus,
  Smartphone,
  ScanFace,
  Box,
  Minus,
  Plus,
  Maximize,
  Minimize,
  RotateCcw,
  SquareSplitHorizontal,
  LockKeyhole,
  Mouse,
  Move,
  ZoomIn,
  CircleHelp,
  X,
  createElement,
} from 'lucide'
import { Head, components, type Values } from './mesh'
import { View } from './view'
import { setupCamera } from './web/live'
import { categories, slider } from './controls'

const $ = <E extends HTMLElement = HTMLElement>(selector: string) => document.querySelector<E>(selector)!
const all = <E extends HTMLElement = HTMLElement>(selector: string) => [
  ...document.querySelectorAll<E>(selector),
]
const click = (selector: string, fn: () => void) => {
  $(selector).onclick = fn
}
const pressed = (el: HTMLElement, on: boolean) => el.setAttribute('aria-pressed', String(on))
const busy = $('#busy'),
  file = $<HTMLInputElement>('#file'),
  guide = $<HTMLDialogElement>('#guide')
let head: Head, view: View
let values: Values = {},
  previous: Values = {}
const undo: Values[] = [],
  redo: Values[] = []
let comparing = false,
  space = false,
  category = 0
let timer: number
let previewUrl = ''
const web = import.meta.env.MODE === 'web'
let stopCamera: (() => void) | undefined

createIcons({
  icons: {
    Undo2,
    Redo2,
    Download,
    Upload,
    Video,
    ChevronDown,
    Image,
    ImagePlus,
    Smartphone,
    ScanFace,
    Box,
    Minus,
    Plus,
    Maximize,
    RotateCcw,
    SquareSplitHorizontal,
    LockKeyhole,
    Mouse,
    Move,
    ZoomIn,
    CircleHelp,
    X,
  },
})

function message(text: string) {
  const toast = $('#toast')
  window.clearTimeout(timer)
  toast.textContent = text
  toast.hidden = false
  timer = window.setTimeout(() => (toast.hidden = true), 3800)
}

function sync() {
  for (const row of all('.param')) {
    const n = values[row.dataset.name!] || 0
    const [box, range] = row.querySelectorAll('input')
    row.classList.toggle('changed', n !== 0)
    range.value = String(n)
    if (document.activeElement !== box || box.valueAsNumber !== n) box.value = String(n)
    const fraction = (n - Number(range.min)) / (100 - Number(range.min))
    range.style.setProperty('--p', `calc(${fraction * 100}% + ${7 - fraction * 14}px)`)
  }
  $<HTMLButtonElement>('#undo').disabled = !undo.length
  $<HTMLButtonElement>('#redo').disabled = !redo.length
  pressed($('#compare'), comparing || space)
  $('.compare-tag').hidden = !comparing && !space
  $('#compare span').textContent = comparing ? '편집 화면으로' : '원본 비교'
  view.update(comparing || space ? {} : values)
}

function commit(next: Values) {
  const changed = Object.keys({ ...previous, ...next }).some((k) => (previous[k] || 0) !== (next[k] || 0))
  if (changed) {
    undo.push(previous)
    if (undo.length > 100) undo.shift()
    redo.length = 0
  }
  previous = values = next
  comparing = false
  sync()
}

function historyStep(from: Values[], to: Values[]) {
  if (!from.length) return
  to.push(previous)
  previous = values = from.pop()!
  comparing = false
  sync()
}

function showCategory(index: number) {
  category = index
  all('nav button').forEach((b, i) => pressed(b, i === index))
  const sliders = $('#sliders')
  const photo = head.expression && index === 4 ? slider('photoExpression', '사진 속 표정', 0) : ''
  sliders.innerHTML = photo + categories[index].controls.map((args) => slider(...args)).join('')
  sliders.scrollTop = 0
  for (const row of all('.param')) {
    const key = row.dataset.name!
    const [box, range] = row.querySelectorAll('input')
    range.oninput = () => {
      comparing = false
      values = { ...values, [key]: range.valueAsNumber }
      sync()
    }
    range.onchange = () => commit(values)
    range.ondblclick = () => commit({ ...values, [key]: 0 })
    box.onfocus = () => box.select()
    box.onkeydown = (e) => {
      if (e.key === 'Enter') box.blur()
      if (e.key === 'Escape') {
        box.value = String(values[key] || 0)
        box.blur()
      }
    }
    box.onchange = () => {
      const val = Math.max(Number(box.min), Math.min(100, Math.round(box.valueAsNumber || 0)))
      commit({ ...values, [key]: val })
    }
  }
  sync()
}

function switchMode(mode: string) {
  all('.modes button').forEach((b) => pressed(b, b.id === mode))
  view.setMode(mode)
}

function loadModel(name: string, points?: Float32Array, url?: string, source?: HTMLImageElement) {
  const photo = !!url
  head.setFace(points?.subarray(0, components * 2))
  view.setProjection(
    points?.subarray(components * 2, components * 3),
    source,
    points?.subarray(components * 3),
  )
  switchMode('solid')
  $('#texture').hidden = !photo
  previous = values = {}
  undo.length = redo.length = 0
  comparing = space = false
  $('#name').textContent = name
  $('#reference').hidden = !photo
  $('#reference').classList.remove('large')
  if (previewUrl) URL.revokeObjectURL(previewUrl)
  const img = $<HTMLImageElement>('#photo')
  img.removeAttribute('src')
  if (url) img.src = previewUrl = url
  view.reset(photo ? 0 : undefined, photo ? 0 : undefined)
  showCategory(0)
}

async function localPhoto(photo: Blob) {
  const response = await fetch('/api/face', { method: 'POST', body: photo })
  if (!response.ok) {
    const error = await response.json().catch(() => ({}))
    throw new Error(error.detail || '로컬 서버에 연결할 수 없습니다. 실행 상태를 확인해 주세요.')
  }
  const buffer = await response.arrayBuffer()
  const bytes = (components * 3 + 3) * 4
  if (buffer.byteLength <= bytes) throw new Error('3D 데이터가 올바르지 않습니다.')
  return {
    data: new Float32Array(buffer, 0, components * 3 + 3),
    jpeg: new Blob([buffer.slice(bytes)], { type: 'image/jpeg' }),
  }
}

async function upload(photo: Blob, name: string) {
  if (!busy.hidden) return
  if (photo.size > 25 * 1024 * 1024) return message('25MB 이하의 사진을 선택해 주세요.')
  stopCamera?.()
  $('#busy strong').textContent = '얼굴을 3D로 변환하는 중'
  $('#busy span:last-child').textContent = '이 기기에서 사진을 분석하고 있습니다.'
  busy.hidden = false
  $('aside').inert = true
  $('header').inert = true
  try {
    const { data, jpeg } = web
      ? await (await import('./web/fit')).fromPhoto(photo, head)
      : await localPhoto(photo)
    const url = URL.createObjectURL(jpeg)
    const source = new window.Image()
    source.src = url
    try {
      await source.decode()
    } catch (error) {
      URL.revokeObjectURL(url)
      throw error
    }
    loadModel(name, data, url, source)
    message('모델이 완성됐습니다. 사진 아이콘을 누르면 얼굴에 사진을 입힐 수 있습니다.')
  } catch (error) {
    message(
      error instanceof Error && !(error instanceof TypeError)
        ? error.message
        : web
          ? '사진 처리에 실패했습니다. 인터넷 연결을 확인하고 다시 시도해 주세요.'
          : '로컬 서버를 실행한 뒤 다시 시도해 주세요.',
    )
  } finally {
    busy.hidden = true
    $('aside').inert = false
    $('header').inert = false
  }
}

function choose(photo?: File) {
  if (photo) void upload(photo, photo.name.replace(/\.[^.]+$/, '') || '사진 모델')
}

function download(url: string, extension: string) {
  const a = document.createElement('a')
  a.href = url
  a.download = 'Forma-Head.' + extension
  a.click()
}

function closeMenus() {
  all('.popup').forEach((menu) => (menu.hidden = true))
  all('[aria-expanded]').forEach((button) => button.setAttribute('aria-expanded', 'false'))
}

function expand(on: boolean) {
  document.body.classList.toggle('wide', on)
  $('#expand').replaceChildren(createElement(on ? Minimize : Maximize))
  $('#expand').title = on ? '뷰어 축소' : '뷰어 확대'
}

function bind() {
  $('nav').innerHTML = categories
    .map((c) => `<button aria-pressed="false"><svg viewBox="0 0 30 30">${c.icon}</svg>${c.label}</button>`)
    .join('')
  all('nav button').forEach((b, i) => (b.onclick = () => showCategory(i)))
  document.addEventListener('click', (e) => {
    const button = (e.target as Element).closest('[aria-expanded]')
    const opening = button?.getAttribute('aria-expanded') === 'false'
    closeMenus()
    if (opening && button) {
      button.setAttribute('aria-expanded', 'true')
      ;(button.nextElementSibling as HTMLElement).hidden = false
    }
  })
  click('#undo', () => historyStep(undo, redo))
  click('#redo', () => historyStep(redo, undo))
  click('#reset', () => commit({}))
  click('#compare', () => {
    comparing = !comparing
    sync()
  })
  all('.modes button').forEach((b) => (b.onclick = () => switchMode(b.id)))
  all('.finishes button').forEach(
    (b, i) =>
      (b.onclick = () => {
        switchMode('solid')
        all('.finishes button').forEach((btn) => pressed(btn, btn === b))
        view.setColor(i)
      }),
  )
  click('#focus', () => view.reset())
  click('#front', () => view.reset(0, 0))
  click('#in', () => view.zoomBy(1.1))
  click('#out', () => view.zoomBy(1 / 1.1))
  click('#zoom', () => view.resetZoom())
  click('#expand', () => expand(!document.body.classList.contains('wide')))
  click('#help', () => guide.showModal())
  click('.close', () => guide.close())
  guide.onclick = (e) => {
    if (e.target === guide) guide.close()
  }
  all('#views button').forEach((b) => (b.onclick = () => view.reset(Number(b.dataset.angle), 0)))
  click('#default', () => loadModel('기본 모델'))
  click('#example', async () => {
    try {
      const res = await fetch('./example.jpg')
      if (!res.ok) throw new Error()
      await upload(await res.blob(), '예시 모델')
    } catch {
      message('예시 사진을 열지 못했습니다.')
    }
  })
  click('#reference', () => $('#reference').classList.toggle('large'))
  click('#upload', () => file.click())
  click('#replace', () => file.click())
  file.onchange = () => {
    choose(file.files?.[0])
    file.value = ''
  }
  window.ondragover = (e) => {
    e.preventDefault()
    if (busy.hidden) $('#drop').hidden = false
  }
  window.ondragleave = (e) => {
    if (!e.relatedTarget) $('#drop').hidden = true
  }
  window.ondrop = (e) => {
    e.preventDefault()
    $('#drop').hidden = true
    choose(e.dataTransfer?.files[0])
  }
  window.onpaste = (e) => {
    if (e.clipboardData?.files.length) choose(e.clipboardData.files[0])
  }
  click('#iphone', () => {
    // Preserve topology order and the neutral face. The phone supplies the
    // expression, so only shape channels belong in the interchange file.
    const shape = Object.fromEntries([...head.channels.keys()].slice(0, 25).map((k) => [k, values[k] ?? 0]))
    const positions = head.deform(comparing || space ? {} : shape)
    const face = new Blob(['FORMA004', positions], { type: 'application/octet-stream' })
    const url = URL.createObjectURL(face)
    download(url, 'forma')
    setTimeout(() => URL.revokeObjectURL(url), 20000)
    message('사진과 표정을 제외한 얼굴형을 저장했습니다. iPhone에서 Forma Live로 열어 주세요.')
  })
  click('#png', () => download(view.snapshot(), 'png'))
  click('#glb', async () => {
    try {
      const url = URL.createObjectURL(await view.glb(comparing || space ? {} : values))
      download(url, 'glb')
      if ($('#texture').getAttribute('aria-pressed') === 'true')
        message('사진을 제외한 3D 형상이 GLB로 저장됩니다.')
      setTimeout(() => URL.revokeObjectURL(url), 20000)
    } catch {
      message('3D 모델을 저장할 수 없습니다.')
    }
  })
  window.onkeydown = (e) => {
    if (e.key === 'Escape') {
      closeMenus()
      expand(false)
      comparing = false
      sync()
    }
    if (guide.open || !busy.hidden || (e.target as HTMLInputElement).type === 'number') return
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault()
      if (e.shiftKey) historyStep(redo, undo)
      else historyStep(undo, redo)
    }
    if (e.code === 'Space') {
      e.preventDefault()
      if (!e.repeat) {
        space = true
        sync()
      }
    }
  }
  function release() {
    if (space) {
      space = false
      sync()
    }
  }
  window.onkeyup = (e) => {
    if (e.code === 'Space') release()
  }
  window.onblur = release
}

async function start() {
  const res = await fetch('./head.bin')
  if (!res.ok) throw new Error('모델 데이터를 읽을 수 없습니다.')
  head = new Head(await res.arrayBuffer())
  view = new View($('#viewport'), head)
  bind()
  if (web) {
    document.body.classList.add('web')
    $('#camera-help').hidden = false
    $('#upload span').textContent = '사진 선택'
    $('#upload').title = '사진 선택'
    stopCamera = setupCamera(view, message)
  }
  showCategory(category)
  busy.hidden = true
}
start().catch((error) => {
  console.error(error)
  $('#busy strong').textContent = '모델을 열 수 없습니다.'
  $('.loader').hidden = true
  $('#busy span:last-child').textContent = 'WebGL 2를 지원하는 브라우저에서 다시 열어 주세요.'
})
