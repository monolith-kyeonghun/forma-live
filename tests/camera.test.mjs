import { chromium, webkit } from 'playwright'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import assert from 'node:assert/strict'

const hosted =
  process.env.FORMA_URL || (process.env.npm_lifecycle_event === 'test:web' ? 'http://127.0.0.1:4173/' : '')
test(
  'Camera-only UI, live matching, expression strength, freeze, privacy and permission errors',
  { skip: !hosted, timeout: 175000 },
  async (t) => {
    const browser = process.env.FORMA_WEBKIT
      ? await webkit.launch()
      : await chromium.launch({ channel: 'chrome', args: ['--enable-unsafe-swiftshader'] })
    t.after(() => browser.close())
    const page = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    })
    const errors = []
    page.on('pageerror', (err) => errors.push(err.message))
    page.on('request', (req) => {
      if (
        req.method() !== 'GET' ||
        (/^https?:/.test(req.url()) && new URL(req.url()).origin !== new URL(hosted).origin)
      )
        errors.push(req.url())
    })
    // A generated GNM sample drives a real MediaPipe detector without
    // requesting hardware permission or sending a photo to the site.
    const data = (await readFile('public/example.jpg')).toString('base64')
    await page.addInitScript((data) => {
      Object.defineProperty(navigator, 'mediaDevices', { value: {} })
      navigator.mediaDevices.getUserMedia = async (options) => {
        if (options.audio !== false || options.video.facingMode !== 'user')
          throw new Error('Unexpected camera options')
        const image = new Image()
        image.src = 'data:image/jpeg;base64,' + data
        await image.decode()
        const canvas = document.createElement('canvas')
        canvas.width = 384
        canvas.height = 480
        const ctx = canvas.getContext('2d')
        const stream = canvas.captureStream(15)
        const track = stream.getVideoTracks()[0]
        window.testTrack = track
        const timer = setInterval(() => {
          if (track.readyState === 'ended') return clearInterval(timer)
          ctx.drawImage(image, 0, 0)
        }, 66)
        return stream
      }
    }, data)
    await page.goto(hosted)
    await page.waitForSelector('#camera:enabled')
    assert.equal(await page.locator('input[type=file], #export, #sliders').count(), 0)
    assert.equal(await page.evaluate(() => !!window.testTrack), false)
    for (const [width, height] of [
      [320, 568],
      [375, 667],
      [390, 844],
      [430, 930],
      [768, 1024],
      [780, 375],
      [1280, 800],
    ]) {
      await page.setViewportSize({ width, height })
      const fits = await page.evaluate(() =>
        ['#camera', '#strength', '#settings', '#viewport'].every((selector) => {
          const rect = document.querySelector(selector).getBoundingClientRect()
          return (
            rect.width > 0 &&
            rect.height > 0 &&
            rect.left >= 0 &&
            rect.right <= innerWidth + 1 &&
            rect.bottom <= innerHeight + 1
          )
        }),
      )
      assert.ok(fits, 'Controls must fit ' + width + 'x' + height)
    }
    await page.setViewportSize({ width: 390, height: 844 })
    const hero = async () => {
      await page.waitForTimeout(160)
      return page.screenshot({ clip: { x: 80, y: 240, width: 230, height: 230 } })
    }
    const trackState = () => page.evaluate(() => window.testTrack.readyState)
    const waitMatch = () => page.locator('#name', { hasText: '내 얼굴 맞춤' }).waitFor({ timeout: 45000 })
    const setStrength = async (n) => {
      await page.locator('#strength').evaluate((el, value) => {
        el.value = value
        el.dispatchEvent(new Event('input'))
      }, n)
      assert.equal(await page.textContent('#percent'), n + '%')
    }
    assert.equal(await page.inputValue('#strength'), '100')
    assert.equal(
      await page.evaluate(() => String(navigator.mediaDevices.getUserMedia).includes('captureStream')),
      true,
    )
    await page.click('#camera')
    await waitMatch()
    assert.equal(await trackState(), 'live')
    await page.click('#hide')
    assert.equal(await page.getAttribute('#hide', 'aria-pressed'), 'false')
    assert.equal(await trackState(), 'live')
    await page.click('#hide')
    await page.click('#settings')
    await page.click('#rematch')
    await waitMatch()
    await setStrength(0)
    const neutral = await hero()
    await setStrength(150)
    assert.ok(!(await hero()).equals(neutral))
    await page.click('#freeze')
    assert.equal(await trackState(), 'ended')
    assert.equal(await page.textContent('#status'), '정지 화면')
    const high = await hero()
    await page.click('#percent')
    assert.equal(await page.inputValue('#strength'), '100')
    const normal = await hero()
    assert.ok(!normal.equals(high))
    await setStrength(0)
    const fitted = await hero()
    assert.ok(!normal.equals(fitted))
    const toggleFace = async () => {
      await page.click('#settings')
      await page.click('#match')
      await page.click('#settings')
    }
    await toggleFace()
    assert.equal(await page.textContent('#name'), 'GNM Head')
    assert.ok(!(await hero()).equals(fitted))
    await toggleFace()
    assert.ok((await hero()).equals(fitted))
    await page.click('#camera')
    await waitMatch()
    await page.click('#precision')
    await page.click('#dismiss')
    await page.click('#precision')
    await page.click('#begin')
    await page.locator('#name', { hasText: '정밀 맞춤 · 1방향' }).waitFor({ timeout: 90000 })
    await page.click('#precision')
    await page.locator('#hint').waitFor({ state: 'hidden' })
    assert.equal(await trackState(), 'live')
    await page.click('#freeze')
    assert.equal(await trackState(), 'ended')
    assert.equal(await page.getAttribute('#natural', 'aria-pressed'), 'true')
    const textured = await hero()
    await page.click('#natural')
    assert.ok(!(await hero()).equals(textured))
    await page.click('#stop')
    assert.equal(await page.isVisible('#natural'), false)
    assert.equal(await trackState(), 'ended')
    assert.equal(await page.textContent('#name'), 'GNM Head')
    await page.click('#camera')
    await waitMatch()
    await page.evaluate(() => window.dispatchEvent(new Event('pagehide')))
    assert.equal(await trackState(), 'ended')
    await page.evaluate(() => {
      navigator.mediaDevices.getUserMedia = async () => {
        throw new DOMException('denied', 'NotAllowedError')
      }
    })
    await page.click('#camera')
    await page.getByText(/카메라 접근을 허용/).waitFor()
    assert.equal(await page.textContent('#status'), '대기 중')
    assert.deepEqual(errors, [])
  },
)
