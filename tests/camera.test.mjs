import { chromium } from 'playwright'
import test from 'node:test'
import assert from 'node:assert/strict'

test(
  'Web camera tracks a synthetic face and stops on demand',
  { skip: !process.env.FORMA_URL, timeout: 90000 },
  async (t) => {
    const browser = await chromium.launch({ channel: 'chrome', args: ['--enable-unsafe-swiftshader'] })
    t.after(() => browser.close())
    const page = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    })
    const errors = []
    page.on('pageerror', (e) => errors.push(e.message))
    page.on('request', (r) => {
      if (r.method() !== 'GET') errors.push(r.method())
    })
    await page.addInitScript(() => {
      navigator.mediaDevices.getUserMedia = async (options) => {
        if (options.audio !== false || options.video.facingMode !== 'user')
          throw new Error('unexpected media constraints')
        const image = new Image()
        image.src = './example.jpg'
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
    })
    await page.goto(process.env.FORMA_URL)
    await page.waitForSelector('#camera:not([hidden])')
    for (const width of [320, 375, 390, 430, 768, 1024]) {
      await page.setViewportSize({ width, height: 844 })
      assert.ok(
        await page.evaluate(
          () => document.querySelector('#export').getBoundingClientRect().right <= innerWidth,
        ),
      )
    }
    await page.setViewportSize({ width: 390, height: 844 })
    await page.click('#camera')
    await page.waitForSelector('#preview.tracking')
    assert.equal(await page.evaluate(() => window.testTrack.readyState), 'live')
    await page.click('#preview')
    assert.equal(await page.evaluate(() => window.testTrack.readyState), 'ended')
    assert.equal(await page.getAttribute('#camera', 'aria-pressed'), 'false')
    await page.click('#source')
    await page.click('#example')
    await page.waitForSelector('#texture:not([hidden])')
    await page.click('#camera')
    await page.waitForSelector('#preview.tracking')
    await page.click('#camera')
    assert.equal(await page.evaluate(() => window.testTrack.readyState), 'ended')
    await page.evaluate(() => {
      navigator.mediaDevices.getUserMedia = async () => {
        throw new DOMException('denied', 'NotAllowedError')
      }
    })
    await page.click('#camera')
    await page.getByText(/카메라 접근이 차단/).waitFor()
    assert.equal(await page.getAttribute('#camera', 'aria-pressed'), 'false')
    assert.deepEqual(errors, [])
  },
)
