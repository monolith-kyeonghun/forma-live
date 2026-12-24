import test from 'node:test'
import { validateBytes } from 'gltf-validator'
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { chromium } from 'playwright'

test('GNM photo import, editing, comparison, export and phone layout', { timeout: 90000 }, async (t) => {
  const browser = await chromium.launch({ channel: 'chrome', args: ['--enable-unsafe-swiftshader'] })
  t.after(() => browser.close())
  const page = await browser.newPage({ viewport: { width: 1280, height: 800 } })
  const errors = []
  page.on('pageerror', (error) => errors.push(error.message))
  page.on('console', (m) => {
    if (m.type() === 'warning') console.warn(m.text().slice(0, 160))
  })
  const external = []
  if (process.env.FORMA_URL) {
    page.on('request', (req) => {
      if (
        req.method() !== 'GET' ||
        (/^https?:/.test(req.url()) && new URL(req.url()).origin !== new URL(process.env.FORMA_URL).origin)
      )
        external.push(req.url())
    })
  }
  await page.goto(process.env.FORMA_URL || 'http://127.0.0.1:8765/')
  await page.waitForSelector('#busy[hidden]', { state: 'attached' })
  const shot = async () => {
    await page.evaluate(() => document.fonts.ready)
    await page.evaluate(
      () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))),
    )
    await page.waitForTimeout(200)
    return page.screenshot({ clip: { x: 302, y: 205, width: 335, height: 331 } })
  }
  const range = page.locator('#width')
  await shot()
  const original = await shot()
  await range.press('End')
  assert.equal(await range.inputValue(), '100')
  assert.ok(!(await shot()).equals(original))
  await page.click('#undo')
  assert.equal(await range.inputValue(), '0')
  await page.click('#redo')
  assert.equal(await range.inputValue(), '100')
  await page.click('#compare')
  assert.ok((await shot()).equals(original))
  await page.click('#compare')
  await page.click('#reset')
  assert.equal(await range.inputValue(), '0')
  await page.click('#wire')
  assert.ok(!(await shot()).equals(original))
  await page.click('#solid')
  await page.click('#in')
  await page.locator('#zoom', { hasText: '110%' }).waitFor()
  assert.equal(await page.textContent('#zoom'), '110%')
  await page.click('#focus')
  await page.setInputFiles('#file', 'public/example.jpg')
  await page.waitForSelector('#reference:not([hidden])')
  await page.waitForSelector('#busy[hidden]', { state: 'attached' })
  const uploaded = await shot()
  assert.ok(!uploaded.equals(original))
  await page.click('#texture')
  assert.ok(!(await shot()).equals(uploaded))
  await page.click('#solid')
  let count = 0
  for (const tab of await page.locator('nav button').all()) {
    await tab.click()
    for (const param of await page.locator('.param input[type=range]').all()) {
      await param.press('ArrowRight')
      assert.equal(await param.inputValue(), '1')
      count++
    }
  }
  assert.equal(count, 32)
  await page.locator('#photoExpression').press('End')
  await page.locator('#smile').press('End')
  const exportFace = async () => {
    await page.click('#export')
    const event = page.waitForEvent('download')
    await page.click('#iphone')
    const file = await event
    assert.equal(file.suggestedFilename(), 'Forma-Head.forma')
    const bytes = await readFile(await file.path())
    assert.equal(bytes.toString('ascii', 0, 8), 'FORMA004')
    assert.equal(bytes.length, 8 + 17821 * 3 * 4)
    if (process.env.FORMA_TEST_EXPORT) await file.saveAs(process.env.FORMA_TEST_EXPORT)
    return bytes
  }
  const neutralFile = await exportFace()
  await page.locator('#photoExpression').press('Home')
  await page.locator('#smile').press('Home')
  assert.ok((await exportFace()).equals(neutralFile))
  await page.click('#reset')
  await page.getByRole('button', { name: '코', exact: true }).click()
  const field = page.getByRole('spinbutton', { name: '코 높이 수치' })
  await field.fill('75')
  await field.press('Enter')
  assert.equal(await page.inputValue('#noseHeight'), '75')
  assert.ok(!(await shot()).equals(uploaded))
  assert.ok(!(await exportFace()).equals(neutralFile))
  await page.keyboard.down('Space')
  assert.ok((await shot()).equals(uploaded))
  await page.keyboard.up('Space')
  await page.click('#export')
  const glb = page.waitForEvent('download')
  await page.click('#glb')
  const data = await readFile(await (await glb).path())
  assert.equal(data.toString('ascii', 0, 4), 'glTF')
  assert.equal(data.readUInt32LE(8), data.length)
  const doc = JSON.parse(data.toString('utf8', 20, 20 + data.readUInt32LE(12)))
  const report = await validateBytes(new Uint8Array(data))
  assert.equal(report.issues.numErrors, 0, JSON.stringify(report.issues.messages.slice(0, 3)))
  assert.equal(report.issues.numWarnings, 0, JSON.stringify(report.issues.messages.slice(0, 3)))
  const reopened = await new GLTFLoader().parseAsync(Uint8Array.from(data).buffer, '')
  const exported = reopened.scene.getObjectByName('Forma_GNM_Head')
  exported.geometry.computeBoundingBox()
  const bounds = exported.geometry.boundingBox
  assert.ok(bounds.max.y - bounds.min.y > 0.25)
  assert.equal(doc.images, undefined)
  const primitive = doc.meshes[0].primitives[0]
  assert.ok(doc.accessors[primitive.attributes.POSITION].count > 17000)
  assert.ok(doc.accessors[primitive.indices].count > 100000)
  await page.click('#export')
  const png = page.waitForEvent('download')
  await page.click('#png')
  const image = await readFile(await (await png).path())
  assert.equal(image.toString('ascii', 1, 4), 'PNG')
  assert.ok(image.length > 10000)
  const dims = await page.evaluate(async (png) => {
    const im = new Image()
    im.src = 'data:image/png;base64,' + png
    await im.decode()
    return [im.width, im.height]
  }, image.toString('base64'))
  assert.ok(dims[0] > 500 && dims[1] > 500)
  await page.setInputFiles('#file', { name: 'bad.jpg', mimeType: 'image/jpeg', buffer: Buffer.from('bad') })
  await page.getByText(/사진을 읽을 수 없/).waitFor()
  assert.equal(await page.inputValue('#noseHeight'), '75')
  await page.setViewportSize({ width: 390, height: 844 })
  await page.click('#expand')
  await page.keyboard.press('Escape')
  await page.getByRole('button', { name: '얼굴형', exact: true }).click()
  await page.locator('#chin').press('Home')
  assert.equal(await page.inputValue('#chin'), '-100')
  assert.equal(await page.evaluate(() => document.body.scrollWidth), 390)
  assert.deepEqual(errors, [])
  assert.deepEqual(external, [])
})
