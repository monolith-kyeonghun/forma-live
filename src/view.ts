import * as T from 'three'
import { Head, Surface, compact, type Values } from './mesh'

const clamp = T.MathUtils.clamp
const rad = Math.PI / 180
const palette = ['#e5e1df', '#c3cbdb', '#dda987', '#a69fc9']
const startYaw = 21
const startPitch = 4

function clay() {
  return new T.ShaderMaterial({
    uniforms: {
      skin: { value: new T.Color() },
      photo: { value: null as T.Texture | null },
      usePhoto: { value: 0 },
      tint: { value: new T.Color(palette[0]) },
      wire: { value: 0 },
    },
    vertexShader: `
      varying vec3 n;
      varying float ao;
      attribute vec3 color;
      attribute vec3 projectionUV;
      varying vec3 photoUV;
      void main(){
        n = normalMatrix * normal;
        ao = color.r;
        photoUV = projectionUV;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.);
      }`,
    fragmentShader: `
      varying vec3 n;
      varying float ao;
      uniform vec3 skin;
      uniform vec3 tint;
      varying vec3 photoUV;
      uniform sampler2D photo;
      uniform float usePhoto;
      uniform float wire;
      float soft(float x, float w) {
        return (x + sqrt(x*x + w*w)) * .5;
      }
      void main(){
        vec3 N = normalize(n);
        vec3 L = normalize(vec3(-.66,.84,.63));
        vec3 H = normalize(L + vec3(0.,0.,1.));
        float key = soft(dot(N,L),.23);
        float fill = soft(dot(N,normalize(vec3(.9,.28,.22))),.4);
        float edge = pow(max(0.,dot(N,normalize(vec3(.86,.51,-.46)))),3.);
        float fresnel = pow(1. - max(0.,N.z), 3.);
        vec3 ambient = mix(vec3(.082,.064,.061),vec3(.25,.26,.32), N.y*.5+.5);
        vec3 light = ambient + vec3(.92,.875,.825)*key + vec3(.18,.205,.30)*fill;
        light += edge*vec3(.65,.73,1.) + fresnel*vec3(.11,.13,.19);
        vec3 spec = vec3(.072)*pow(max(0.,dot(N,H)),24.);
        vec3 color = (tint*light + spec)*pow(max(.01,ao),1.7);
        color = mix(color, vec3(.092,.082,.155)*light*ao, wire);
        if(usePhoto > .5){
          vec3 surface = texture2D(photo, photoUV.xy).rgb;
          vec3 skinLight = (.25 + 1.02 * light) * skin * pow(max(.01,ao),1.32) + spec * .4 + vec3(.05,.052,.066) * fresnel;
          color = mix(skinLight, surface * (.84 + .21 * light), max(0.,photoUV.z));
          if(photoUV.z < -.02) {
            vec3 oral = mix(vec3(.23,.047,.05), vec3(.85,.80,.72), smoothstep(1.3,1.7,-photoUV.z));
            color = mix(color, oral * light * pow(ao,1.25), smoothstep(.02,.6,-photoUV.z));
          }
        }
        gl_FragColor = vec4(color,1.);
        #include <colorspace_fragment>
      }`,
  })
}

export class View {
  private renderer: T.WebGLRenderer
  private scene = new T.Scene()
  private cam = new T.OrthographicCamera(-1, 1, 1, -1, 0.1, 2500)
  private pivot = new T.Group()
  private liveRotation = new T.Quaternion()
  private liveMotion?: Float32Array
  private edits: Values = {}
  private surface: Surface
  private material = clay()
  private solid = new T.BufferGeometry()
  private wire: T.LineSegments
  private position: T.BufferAttribute
  private width = 1
  private height = 1
  private extent = 460
  private panX = 0
  private panY = 0
  private yaw = startYaw
  private pitch = startPitch
  private zoom = 1
  private raf = 0
  private gestures = new Map<number, { x: number; y: number }>()
  private axis = document.querySelector<SVGSVGElement>('#axis')
  private zoomText = document.querySelector<HTMLElement>('#zoom')

  constructor(
    private canvas: HTMLCanvasElement,
    private head: Head,
  ) {
    this.renderer = new T.WebGLRenderer({ canvas, antialias: true, alpha: true })
    this.renderer.setPixelRatio(Math.min(2, window.devicePixelRatio || 1))
    this.surface = new Surface(head.quads)
    this.position = new T.BufferAttribute(new Float32Array(this.surface.size * 3), 3)
    this.position.setUsage(T.DynamicDrawUsage)
    const colors = new Float32Array(head.shades.length * 3)
    head.shades.forEach((shade, i) => colors.fill(shade / 255, 3 * i, 3 * i + 3))
    this.solid.setAttribute('color', new T.BufferAttribute(this.surface.smooth(colors), 3))
    this.solid.setAttribute('position', this.position)
    this.solid.setIndex(new T.BufferAttribute(this.surface.triangles, 1))
    this.solid.setAttribute('projectionUV', new T.BufferAttribute(new Float32Array(this.surface.size * 3), 3))
    const mesh = new T.Mesh(this.solid, this.material)
    const lines = new T.BufferGeometry()
    lines.setAttribute('position', this.position)
    lines.setIndex(new T.BufferAttribute(this.surface.lines, 1))
    this.wire = new T.LineSegments(
      lines,
      new T.LineBasicMaterial({ color: 0xb4adff, transparent: true, opacity: 0.68 }),
    )
    this.wire.visible = false
    mesh.position.set(0, -237, -22)
    this.wire.position.copy(mesh.position)
    this.pivot.add(mesh, this.wire)
    this.scene.add(this.pivot)
    this.cam.position.z = 800
    this.bindGesture()
    this.update({})
    new ResizeObserver(() => this.resize()).observe(canvas)
    this.resize()
  }

  track(motion?: Float32Array, rotation?: T.Quaternion) {
    this.liveMotion = motion
    if (rotation) this.liveRotation.copy(rotation)
    else this.liveRotation.identity()
    this.update(this.edits)
  }

  private current(values: Values) {
    const positions = this.head.deform(values)
    if (this.liveMotion) {
      for (let i = 0; i < positions.length; i++) positions[i] += this.liveMotion[i]
    }
    return positions
  }

  update(values: Values) {
    this.edits = values
    this.surface.smooth(this.current(values), this.position.array as Float32Array)
    this.position.needsUpdate = true
    this.solid.computeVertexNormals()
    this.draw()
  }

  setProjection(uv?: Float32Array, source?: HTMLImageElement | HTMLCanvasElement, skin?: Float32Array) {
    const image = this.material.uniforms.photo
    image.value?.dispose()
    image.value = null
    if (uv && source && skin) {
      this.material.uniforms.skin.value.fromArray(skin).convertSRGBToLinear()
      image.value = new T.Texture(source)
      image.value.colorSpace = T.SRGBColorSpace
      image.value.flipY = false
      image.value.needsUpdate = true
      const attribute = this.solid.getAttribute('projectionUV')
      this.surface.smooth(uv, attribute.array as Float32Array)
      attribute.needsUpdate = true
    }
  }

  setMode(mode: string) {
    const on = mode === 'wire'
    this.material.uniforms.usePhoto.value = mode === 'texture' ? 1 : 0
    this.wire.visible = on
    this.material.uniforms.wire.value = on ? 1 : 0
    this.material.polygonOffset = on
    this.material.polygonOffsetFactor = 1
    this.material.polygonOffsetUnits = 1
    this.draw()
  }

  setColor(index: number) {
    this.material.uniforms.tint.value.set(palette[index])
    this.draw()
  }

  reset(yaw = startYaw, pitch = startPitch) {
    this.yaw = yaw
    this.pitch = pitch
    this.panX = this.panY = 0
    this.zoom = 1
    this.draw()
  }

  resetZoom() {
    this.zoom = 1
    this.draw()
  }

  zoomBy(multiplier: number) {
    this.zoom = clamp(this.zoom * multiplier, 0.5, 4)
    this.draw()
  }

  private resize() {
    this.width = this.canvas.clientWidth
    this.height = this.canvas.clientHeight
    if (!this.width || !this.height) return
    this.extent = Math.max(
      458,
      this.height < 360 ? 543 : this.height < 560 ? 491 : 0,
      (330 * this.height) / this.width,
    )
    if (!this.axis) this.extent = Math.max(442, (316 * this.height) / this.width)
    this.renderer.setSize(this.width, this.height, false)
    this.draw()
  }

  private draw() {
    if (this.raf) return
    this.raf = requestAnimationFrame(() => {
      this.raf = 0
      this.render()
    })
  }

  private render() {
    const cam = this.cam
    cam.top = this.extent / (2 * this.zoom)
    cam.right = (cam.top * this.width) / this.height
    cam.left = -cam.right
    cam.bottom = -cam.top
    cam.updateProjectionMatrix()
    this.pivot.rotation.set(this.pitch * rad, this.yaw * rad, 0, 'XYZ')
    this.pivot.quaternion.multiply(this.liveRotation)
    this.pivot.position.set(this.panX, this.panY, 0)
    this.renderer.render(this.scene, cam)
    if (!this.axis || !this.zoomText) return
    this.zoomText.textContent = Math.round(this.zoom * 100) + '%'
    const axes = ['X', 'Y', 'Z'].map((label, i) => {
      const p = new T.Vector3().setComponent(i, 1).applyQuaternion(this.pivot.quaternion)
      const x = 40 + p.x * 29,
        y = 40 - p.y * 29 + p.z * 12
      const color = ['#ff8186', '#73d7a0', '#7aaaff'][i]
      return {
        z: p.z,
        draw: `<line x1="40" y1="40" x2="${x}" y2="${y}" stroke="${color}" stroke-width="1.6"/>
        <circle cx="${x}" cy="${y}" r="7.5" fill="${color}"/><text x="${x}" y="${y + 3.4}" text-anchor="middle">${label}</text>`,
      }
    })
    this.axis.innerHTML = axes
      .sort((a, b) => a.z - b.z)
      .map((a) => a.draw)
      .join('')
  }

  private bindGesture() {
    const c = this.canvas,
      touches = this.gestures
    c.oncontextmenu = (e) => e.preventDefault()
    c.onpointerdown = (e) => {
      c.setPointerCapture(e.pointerId)
      touches.set(e.pointerId, { x: e.clientX, y: e.clientY })
    }
    c.onlostpointercapture = (e) => {
      touches.delete(e.pointerId)
    }
    c.onpointermove = (e) => {
      const last = touches.get(e.pointerId)
      if (!last) return
      const dx = e.clientX - last.x,
        dy = e.clientY - last.y
      const next = { x: e.clientX, y: e.clientY }
      touches.set(e.pointerId, next)
      const other = [...touches.values()].find((t) => t !== next)
      if (other) {
        const distance = (p: typeof last) => Math.max(1, Math.hypot(p.x - other.x, p.y - other.y))
        this.zoomBy(distance(next) / distance(last))
      }
      if (other || e.shiftKey || e.buttons & 6) {
        const speed = (this.extent / this.zoom / this.height) * (other ? 0.5 : 1)
        this.panX += dx * speed
        this.panY -= dy * speed
      } else {
        this.yaw += dx * 0.4
        this.pitch = clamp(this.pitch + dy * 0.38, -89, 89)
      }
      this.draw()
    }
    c.onwheel = (e) => {
      e.preventDefault()
      this.zoomBy(Math.exp(-clamp(e.deltaY, -100, 100) * (e.ctrlKey ? 0.012 : 0.0017)))
    }
    c.ondblclick = () => this.reset()
  }

  snapshot() {
    this.render()
    return this.canvas.toDataURL('image/png')
  }

  async glb(values: Values) {
    const { GLTFExporter } = await import('three/examples/jsm/exporters/GLTFExporter.js')
    const points = this.surface.smooth(this.current(values))
    const colors = this.solid.getAttribute('color').array as Float32Array
    const { triangles, positions, shades } = compact(this.surface.triangles, points, colors)
    const geometry = new T.BufferGeometry()
    geometry.setAttribute('position', new T.BufferAttribute(positions, 3))
    geometry.setAttribute('color', new T.BufferAttribute(shades, 3))
    geometry.setIndex(new T.BufferAttribute(triangles, 1))
    geometry.computeVertexNormals()
    const material = new T.MeshStandardMaterial({
      vertexColors: true,
      color: this.material.uniforms.tint.value.clone(),
      roughness: 0.76,
    })
    const mesh = new T.Mesh(geometry, material)
    mesh.name = 'Forma_GNM_Head'
    const binary = (await new GLTFExporter().parseAsync(mesh, { binary: true })) as ArrayBuffer
    geometry.dispose()
    material.dispose()
    return new Blob([binary], { type: 'model/gltf-binary' })
  }
}
