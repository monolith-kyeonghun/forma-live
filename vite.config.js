import { readFileSync, readdirSync } from 'node:fs'
import { defineConfig } from 'vite'

// The local Mac editor and the hosted camera have independent entry points.
export default defineConfig(({ mode }) => {
  if (mode !== 'web') return { server: { proxy: { '/api': 'http://127.0.0.1:8765' } } }
  return {
    root: 'web',
    publicDir: false,
    base: './',
    build: { outDir: '../dist-web', emptyOutDir: true },
    plugins: [
      {
        name: 'camera-assets',
        apply: 'build',
        buildStart() {
          const { points, quads } = JSON.parse(readFileSync('src/mesh.json', 'utf8'))
          // Omit the local editor's 31 manual slider fields on mobile.
          const source = readFileSync('public/head.bin').subarray(0, points * 13 + quads * 8)
          this.emitFile({ type: 'asset', fileName: 'live-head.bin', source })
          for (const ext of ['js', 'wasm']) {
            const file = 'litert_wasm_compat_internal.' + ext
            this.emitFile({
              type: 'asset',
              fileName: 'assets/' + file,
              source: readFileSync('node_modules/@litertjs/core/wasm/' + file),
            })
          }
          for (const fileName of readdirSync('public')) {
            if (fileName === 'forma.svg' || fileName.endsWith('-LICENSE.txt')) {
              this.emitFile({ type: 'asset', fileName, source: readFileSync('public/' + fileName) })
            }
          }
        },
      },
    ],
  }
})
