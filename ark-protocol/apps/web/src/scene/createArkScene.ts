import * as THREE from 'three';
import { Reflector } from 'three/examples/jsm/objects/Reflector.js';
import { EffectComposer } from 'three/examples/jsm/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/examples/jsm/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/examples/jsm/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/examples/jsm/postprocessing/OutputPass.js';
import { ShaderPass } from 'three/examples/jsm/postprocessing/ShaderPass.js';
import { RoundedBoxGeometry } from 'three/examples/jsm/geometries/RoundedBoxGeometry.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';

import { TR } from '../i18n/tr';
import {
  CYCLE,
  FIN,
  PROP,
  REP,
  TRAVEL,
  challengeWindow,
  ease,
  finalizedTxShort,
  outBack,
  outCubic,
  scenario,
} from './scenario';
import {
  PLATE_FRAGMENT_SHADER,
  PLATE_VERTEX_SHADER,
  SHELL_FRAGMENT_SHADER,
  SHELL_VERTEX_SHADER,
  STREAK_FRAGMENT_SHADER,
  STREAK_VERTEX_SHADER,
  WaterShader,
  createFilmShader,
} from './shaders';
import type {
  ArkSceneHandle,
  ArkSceneOptions,
  CameraPose,
  SceneDriver,
  SceneState,
  SetCameraOptions,
} from './types';

interface PlateSpec {
  tex: THREE.Texture;
  aspect: number;
  hy: number;
}

interface MonolithItem {
  g: THREE.Group;
  body: THREE.Mesh<RoundedBoxGeometry, THREE.MeshPhysicalMaterial>;
  seam: THREE.Mesh<THREE.BoxGeometry, THREE.MeshBasicMaterial>;
  haloMat: THREE.MeshBasicMaterial;
  shadow: THREE.Mesh<THREE.PlaneGeometry, THREE.MeshBasicMaterial>;
  top: THREE.Vector3;
  emit: THREE.Vector3;
}

interface PulseItem {
  curve: THREE.QuadraticBezierCurve3 | null;
  mat: THREE.ShaderMaterial;
  head: THREE.Mesh<THREE.SphereGeometry, THREE.MeshBasicMaterial>;
  streak: THREE.Mesh<THREE.BufferGeometry, THREE.ShaderMaterial>;
  path: THREE.Mesh<THREE.BufferGeometry, THREE.MeshBasicMaterial>;
}

const CSS = { ok: 'var(--ok)', off: 'var(--off)', amb: 'var(--amb)' } as const;
const SWAY = { wide: 0.08, narrow: 0.03 } as const;

const H = 2.9;
const W = 0.78;
const D = 0.24;
const RING_Y = 0.95;
const RING_R = 1.62;
const CORE_Y = 2.75;

function blobTexture(): THREE.CanvasTexture {
  const c = document.createElement('canvas');
  c.width = c.height = 256;
  const x = c.getContext('2d');
  if (x) {
    const g = x.createRadialGradient(128, 128, 0, 128, 128, 128);
    g.addColorStop(0, 'rgba(0,0,0,0.85)');
    g.addColorStop(0.35, 'rgba(0,0,0,0.38)');
    g.addColorStop(1, 'rgba(0,0,0,0)');
    x.fillStyle = g;
    x.fillRect(0, 0, 256, 256);
  }
  return new THREE.CanvasTexture(c);
}

function auraTexture(): THREE.CanvasTexture {
  const c = document.createElement('canvas');
  c.width = c.height = 256;
  const x = c.getContext('2d');
  if (x) {
    const g = x.createRadialGradient(128, 128, 0, 128, 128, 128);
    g.addColorStop(0, 'rgba(255,255,255,1)');
    g.addColorStop(0.25, 'rgba(255,255,255,0.35)');
    g.addColorStop(1, 'rgba(255,255,255,0)');
    x.fillStyle = g;
    x.fillRect(0, 0, 256, 256);
  }
  return new THREE.CanvasTexture(c);
}

function gemGeometry(): THREE.BufferGeometry {
  const pts = [
    new THREE.Vector2(0.0001, -1.12),
    new THREE.Vector2(0.5, -0.5),
    new THREE.Vector2(0.5, 0.52),
    new THREE.Vector2(0.0001, 1.18),
  ];
  const g = new THREE.LatheGeometry(pts, 6).toNonIndexed();
  g.computeVertexNormals();
  return g;
}

function getHeroPose(narrow: boolean): CameraPose {
  return narrow
    ? { pos: [0, 1.9, 16.5], look: [0, 1.6, 0] }
    : { pos: [0, 1.45, 12.2], look: [0, 1.25, 0] };
}

function clampScrubT(T: number): number {
  return Math.max(0, Math.min(T, CYCLE - 0.0001));
}

function poseDeltaSq(a: CameraPose, b: CameraPose): number {
  const dx = a.pos[0] - b.pos[0];
  const dy = a.pos[1] - b.pos[1];
  const dz = a.pos[2] - b.pos[2];
  const lx = a.look[0] - b.look[0];
  const ly = a.look[1] - b.look[1];
  const lz = a.look[2] - b.look[2];
  return dx * dx + dy * dy + dz * dz + lx * lx + ly * ly + lz * lz;
}

export function createArkScene(opts: ArkSceneOptions): ArkSceneHandle {
  const { canvas, stage, overlay, debugTime, staticFrame, onReady } = opts;
  const isStatic = debugTime !== undefined || staticFrame === true;
  const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const baseUrl = import.meta.env.BASE_URL;

  let disposed = false;
  let isReady = false;
  let t0 = performance.now() - 300;
  let lastRenderedT = 0.3;
  let driver: SceneDriver = opts.initialDriver
    ? opts.initialDriver.mode === 'scrub'
      ? { mode: 'scrub', T: clampScrubT(opts.initialDriver.T) }
      : { mode: 'loop' }
    : { mode: 'loop' };
  let customPose: CameraPose | null = opts.initialCamera
    ? {
        pos: [opts.initialCamera.pos[0], opts.initialCamera.pos[1], opts.initialCamera.pos[2]],
        look: [opts.initialCamera.look[0], opts.initialCamera.look[1], opts.initialCamera.look[2]],
      }
    : null;
  let storyLayout = opts.initialStoryLayout === true;
  let snapNextCamera = isStatic;
  let fadeTimer: number | null = null;
  let cleanupResources: (() => void) | null = null;
  let requestWake: (() => void) | null = null;

  function triggerReducedMotionCrossfade(): void {
    if (isStatic || disposed) return;
    if (fadeTimer !== null) {
      window.clearTimeout(fadeTimer);
      fadeTimer = null;
    }
    canvas.style.transition = 'none';
    canvas.style.opacity = '0';
    void canvas.offsetWidth;
    canvas.style.transition = 'opacity 200ms ease';
    canvas.style.opacity = '1';
    fadeTimer = window.setTimeout(() => {
      fadeTimer = null;
      if (disposed) return;
      canvas.style.transition = '';
      canvas.style.opacity = '';
    }, 210);
  }

  const init = async (): Promise<void> => {
    const tl = new THREE.TextureLoader();
    const [plateWide, plateTall] = await Promise.all([
      tl.loadAsync(`${baseUrl}assets/salt-16x9.jpg`),
      tl.loadAsync(`${baseUrl}assets/salt-9x16.jpg`),
    ]);

    if (disposed) {
      plateWide.dispose();
      plateTall.dispose();
      return;
    }

    const renderer = new THREE.WebGLRenderer({
      canvas,
      antialias: false,
      powerPreference: 'high-performance',
      preserveDrawingBuffer: isStatic,
    });
    renderer.setPixelRatio(Math.min(1.75, window.devicePixelRatio));
    renderer.toneMapping = THREE.NeutralToneMapping;
    renderer.toneMappingExposure = 1.0;
    renderer.setClearColor(0x000000, 0);

    const scene = new THREE.Scene();
    const camera = new THREE.PerspectiveCamera(38, 1, 0.1, 400);

    // ---------- palette (linear HDR colours for emissive things) ----------
    const COL = {
      ok: new THREE.Color('#7DF2C6'),
      off: new THREE.Color('#FF6B3D'),
      amb: new THREE.Color('#FFB547'),
      idle: new THREE.Color('#FFE9C8'),
    };
    const LABEL = TR.outcomes;

    // ---------- photographic plate: a camera-locked backdrop anchored on the horizon ----------
    for (const tex of [plateWide, plateTall]) {
      tex.colorSpace = THREE.SRGBColorSpace;
      tex.anisotropy = 8;
      tex.minFilter = THREE.LinearFilter;
      tex.generateMipmaps = false;
    }

    const PLATES: readonly [PlateSpec, PlateSpec] = [
      { tex: plateWide, aspect: 2000 / 1125, hy: 1 - 0.504 },
      { tex: plateTall, aspect: 1125 / 2000, hy: 1 - 0.3795 },
    ];

    const plateMat = new THREE.ShaderMaterial({
      uniforms: {
        tMap: { value: plateWide },
        uAnchorS: { value: new THREE.Vector2(0.5, 0.5) },
        uAnchorP: { value: new THREE.Vector2(0.5, 0.5) },
        uScale: { value: new THREE.Vector2(1, 1) },
        uExposure: { value: 0.93 },
      },
      vertexShader: PLATE_VERTEX_SHADER,
      fragmentShader: PLATE_FRAGMENT_SHADER,
      depthTest: false,
      depthWrite: false,
    });
    const plateGeo = new THREE.PlaneGeometry(2, 2);
    const plate = new THREE.Mesh(plateGeo, plateMat);
    plate.frustumCulled = false;
    plate.renderOrder = -10;
    plate.layers.set(1);
    camera.layers.enable(1);
    scene.add(plate);

    let plateSel: PlateSpec = PLATES[0];
    const isNarrow = (): boolean => stage.clientWidth < 760;
    const hz = new THREE.Vector3();
    const fwd = new THREE.Vector3();

    function fitPlate(ang: number): void {
      const w = stage.clientWidth;
      const h = stage.clientHeight;
      const sa = w / h;
      camera.getWorldDirection(fwd);
      fwd.y = 0;
      fwd.normalize();
      hz.copy(camera.position).addScaledVector(fwd, 1e5).setY(0).project(camera);
      const hS = (hz.y + 1) / 2;
      const hfov = 2 * Math.atan(Math.tan(THREE.MathUtils.degToRad(camera.fov) / 2) * sa);
      const sway = isNarrow() ? SWAY.narrow : SWAY.wide;
      const shift = reduce ? 0 : ang / hfov;
      const margin = reduce ? 0 : sway / hfov;
      const P = plateSel;
      const dispH = Math.max(
        1,
        hS / P.hy,
        (1 - hS) / (1 - P.hy),
        (sa / P.aspect) * (1 + 2 * margin + 0.01),
      );
      const dispW = (dispH * P.aspect) / sa;
      (plateMat.uniforms.uScale.value as THREE.Vector2).set(1 / dispW, 1 / dispH);
      (plateMat.uniforms.uAnchorS.value as THREE.Vector2).set(0.5 + shift, hS);
      (plateMat.uniforms.uAnchorP.value as THREE.Vector2).set(0.5, P.hy);
    }

    // light the objects with the photo itself, so their clearcoat carries the same clouds
    const pmrem = new THREE.PMREMGenerator(renderer);
    const envTex = plateWide.clone();
    envTex.mapping = THREE.EquirectangularReflectionMapping;
    envTex.needsUpdate = true;
    const envRT = pmrem.fromEquirectangular(envTex);
    scene.environment = envRT.texture;
    scene.environmentIntensity = 1.0;

    // warm key from the camera side, upper right, bright bounce off the salt
    const sun = new THREE.DirectionalLight('#FFEBD2', 2.2);
    sun.position.set(8, 8, 11);
    scene.add(sun);
    const fill = new THREE.HemisphereLight('#C4D8DD', '#D9D0C1', 0.55);
    scene.add(fill);

    // ---------- water: adds only the objects' reflections over the photographed flat ----------
    const mirrorGeo = new THREE.PlaneGeometry(400, 400);
    const mirror = new Reflector(mirrorGeo, {
      clipBias: 0.003,
      textureWidth: 1024,
      textureHeight: 1024,
      color: 0xd6dcda,
      shader: WaterShader,
    });
    mirror.rotation.x = -Math.PI / 2;
    mirror.renderOrder = -5;
    const mirrorMat = mirror.material as THREE.ShaderMaterial;
    Object.assign(mirrorMat, {
      transparent: true,
      depthWrite: false,
      blending: THREE.CustomBlending,
      blendEquation: THREE.AddEquation,
      blendSrc: THREE.OneFactor,
      blendDst: THREE.OneMinusSrcAlphaFactor,
    });
    scene.add(mirror);

    // soft contact shadows, main camera only
    const blobTex = blobTexture();
    function contactShadow(
      sx: number,
      sz: number,
      op: number,
    ): THREE.Mesh<THREE.PlaneGeometry, THREE.MeshBasicMaterial> {
      const m = new THREE.Mesh(
        new THREE.PlaneGeometry(sx, sz),
        new THREE.MeshBasicMaterial({
          map: blobTex,
          color: '#24302F',
          transparent: true,
          opacity: op,
          depthWrite: false,
        }),
      );
      m.rotation.x = -Math.PI / 2;
      m.position.y = 0.006;
      m.renderOrder = -4;
      m.layers.set(1);
      scene.add(m);
      return m;
    }

    // ---------- monoliths (sources): dark stone slabs with a light seam behind ----------
    const SRC_WIDE = [
      new THREE.Vector3(-4.4, 0, -2.0),
      new THREE.Vector3(-3.7, 0, -7.6),
      new THREE.Vector3(4.1, 0, -3.4),
    ];
    const SRC_NARROW = [
      new THREE.Vector3(-2.35, 0, -1.6),
      new THREE.Vector3(-1.5, 0, -9.5),
      new THREE.Vector3(2.4, 0, -3.6),
    ];
    const SRC = SRC_WIDE.map((v) => v.clone());

    const stone = new THREE.MeshPhysicalMaterial({
      color: '#0E1112',
      roughness: 0.38,
      metalness: 0.0,
      clearcoat: 1.0,
      clearcoatRoughness: 0.06,
      envMapIntensity: 1.0,
    });

    const mono: MonolithItem[] = SRC.map(() => {
      const g = new THREE.Group();
      const body = new THREE.Mesh(new RoundedBoxGeometry(W, H, D, 3, 0.025), stone);
      body.position.y = H / 2;
      g.add(body);
      const haloMat = new THREE.MeshBasicMaterial({ color: COL.idle.clone(), toneMapped: false });
      const seam = new THREE.Mesh(new THREE.BoxGeometry(0.03, H * 0.78, 0.01), haloMat);
      seam.position.set(0, H * 0.5, D / 2 + 0.002);
      g.add(seam);
      scene.add(g);
      const shadow = contactShadow(W * 2.6, D * 9, 0.55);
      return { g, body, seam, haloMat, shadow, top: new THREE.Vector3(), emit: new THREE.Vector3() };
    });

    // ---------- quorum ring ----------
    const chrome = new THREE.MeshPhysicalMaterial({
      color: '#ffffff',
      metalness: 1,
      roughness: 0.08,
      envMapIntensity: 1.2,
    });
    const ringGeo = new THREE.TorusGeometry(RING_R, 0.018, 24, 256);
    const ring = new THREE.Mesh(ringGeo, chrome);
    ring.rotation.x = Math.PI / 2;
    ring.position.y = RING_Y;
    scene.add(ring);

    const segs = [0, 1, 2].map((i) => {
      const gap = 0.12;
      const arc = (Math.PI * 2) / 3 - gap;
      const mat = new THREE.MeshStandardMaterial({
        color: '#2A2F30',
        roughness: 0.35,
        metalness: 0.6,
        emissive: new THREE.Color(0),
        emissiveIntensity: 0,
      });
      const m = new THREE.Mesh(new THREE.TorusGeometry(RING_R, 0.04, 16, 120, arc), mat);
      m.rotation.x = Math.PI / 2;
      m.rotation.z = (i * Math.PI * 2) / 3 + gap / 2 + Math.PI / 6;
      m.position.y = RING_Y;
      scene.add(m);
      return m;
    });

    const ringShadow = contactShadow(RING_R * 2.6, RING_R * 2.6, 0.22);

    // ---------- core crystal: faceted gem ----------
    const core = new THREE.Group();
    core.position.set(0, CORE_Y, 0);
    scene.add(core);

    const crystalMat = new THREE.MeshPhysicalMaterial({
      color: '#ffffff',
      transmission: 1,
      thickness: 1.0,
      roughness: 0.0,
      ior: 1.55,
      dispersion: 0.6,
      attenuationColor: COL.ok.clone(),
      attenuationDistance: 3.2,
      specularIntensity: 1,
      envMapIntensity: 1.35,
      clearcoat: 1,
      clearcoatRoughness: 0,
      emissive: COL.ok.clone(),
      emissiveIntensity: 0.06,
    });
    // a studio environment only for the gem: crisp panel highlights read as cut glass
    const roomEnv = new RoomEnvironment();
    const crystalEnvRT = pmrem.fromScene(roomEnv, 0.02);
    roomEnv.dispose();
    crystalMat.envMap = crystalEnvRT.texture;

    const crystalGeo = gemGeometry();
    const crystal = new THREE.Mesh(crystalGeo, crystalMat);
    core.add(crystal);

    const glow = new THREE.PointLight(COL.ok.clone(), 8, 5, 1.6);
    core.add(glow);

    // soft aura behind the gem
    const auraTex = auraTexture();
    const auraMat = new THREE.SpriteMaterial({
      map: auraTex,
      color: COL.ok.clone(),
      transparent: true,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      toneMapped: false,
      opacity: 0.55,
    });
    const aura = new THREE.Sprite(auraMat);
    aura.scale.setScalar(3.4);
    aura.position.z = -0.6;
    core.add(aura);

    // ---------- challenge shell (fresnel) + timer ----------
    const shellMat = new THREE.ShaderMaterial({
      uniforms: { uColor: { value: COL.amb.clone() }, uI: { value: 0 } },
      vertexShader: SHELL_VERTEX_SHADER,
      fragmentShader: SHELL_FRAGMENT_SHADER,
      transparent: true,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      toneMapped: false,
    });
    const shellGeo = new THREE.SphereGeometry(1.45, 64, 48);
    const shell = new THREE.Mesh(shellGeo, shellMat);
    core.add(shell);

    let timerArc: THREE.Mesh<THREE.TorusGeometry, THREE.MeshBasicMaterial> | null = null;
    const timerMat = new THREE.MeshBasicMaterial({
      color: COL.amb.clone().multiplyScalar(2.2),
      toneMapped: false,
    });
    function setTimer(frac: number, visible: boolean): void {
      if (timerArc) {
        core.remove(timerArc);
        timerArc.geometry.dispose();
        timerArc = null;
      }
      if (!visible || frac <= 0.001) return;
      timerArc = new THREE.Mesh(
        new THREE.TorusGeometry(1.55, 0.012, 8, 128, Math.PI * 2 * (1 - frac)),
        timerMat,
      );
      timerArc.rotation.z = Math.PI / 2;
      core.add(timerArc);
    }

    // ---------- finalize ripple on the mirror ----------
    const rippleMat = new THREE.MeshBasicMaterial({
      color: COL.ok.clone(),
      transparent: true,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      toneMapped: false,
      opacity: 0,
    });
    const rippleGeo = new THREE.RingGeometry(0.97, 1, 160);
    const ripple = new THREE.Mesh(rippleGeo, rippleMat);
    ripple.rotation.x = -Math.PI / 2;
    ripple.position.y = 0.01;
    scene.add(ripple);

    // ---------- evidence streaks: light travelling along a channel ----------
    const pulses: PulseItem[] = SRC.map(() => {
      const mat = new THREE.ShaderMaterial({
        uniforms: {
          uHead: { value: -1 },
          uLen: { value: 0.42 },
          uI: { value: 5 },
          uColor: { value: new THREE.Color() },
        },
        vertexShader: STREAK_VERTEX_SHADER,
        fragmentShader: STREAK_FRAGMENT_SHADER,
        transparent: true,
        blending: THREE.AdditiveBlending,
        depthWrite: false,
        toneMapped: false,
      });
      const streak = new THREE.Mesh(new THREE.BufferGeometry(), mat);
      scene.add(streak);
      const path = new THREE.Mesh(
        new THREE.BufferGeometry(),
        new THREE.MeshBasicMaterial({
          color: '#F5F6EE',
          transparent: true,
          opacity: 0.18,
          depthWrite: false,
        }),
      );
      scene.add(path);
      const head = new THREE.Mesh(
        new THREE.SphereGeometry(0.05, 16, 12),
        new THREE.MeshBasicMaterial({ color: new THREE.Color(), toneMapped: false }),
      );
      head.visible = false;
      scene.add(head);
      return { curve: null, mat, head, streak, path };
    });

    // place sources and rebuild their channels for the current layout
    let layoutNarrow: boolean | null = null;
    function layout(narrow: boolean): void {
      if (narrow === layoutNarrow) return;
      layoutNarrow = narrow;
      (narrow ? SRC_NARROW : SRC_WIDE).forEach((p, i) => {
        const m = mono[i];
        m.g.position.copy(p);
        m.g.lookAt(0, 0, 9);
        m.shadow.position.set(p.x, 0.006, p.z);
        m.shadow.rotation.z = -m.g.rotation.y;
        m.top.set(p.x, H + 0.28, p.z);
        m.emit.set(p.x, H * 0.62, p.z + 0.2);
        const c = new THREE.Vector3(0, CORE_Y, 0);
        const dir = m.emit.clone().sub(c).setY(0).normalize();
        const to = c.clone().addScaledVector(dir, 0.85);
        const mid = m.emit.clone().lerp(to, 0.5);
        mid.y += 1.1;
        const curve = new THREE.QuadraticBezierCurve3(m.emit.clone(), mid, to);
        const q = pulses[i];
        q.curve = curve;
        q.streak.geometry.dispose();
        q.streak.geometry = new THREE.TubeGeometry(curve, 160, 0.022, 8, false);
        q.path.geometry.dispose();
        q.path.geometry = new THREE.TubeGeometry(curve, 120, 0.004, 6, false);
      });
    }

    // ---------- post: bloom + film grade/grain ----------
    const rt = new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType, samples: 4 });
    const composer = new EffectComposer(renderer, rt);
    const renderPass = new RenderPass(scene, camera);
    composer.addPass(renderPass);
    const bloom = new UnrealBloomPass(new THREE.Vector2(1, 1), 0.8, 0.7, 1.0);
    composer.addPass(bloom);
    const outputPass = new OutputPass();
    composer.addPass(outputPass);
    const film = new ShaderPass(createFilmShader());
    composer.addPass(film);

    // ---------- overlay refs & projection ----------
    const { tags, state: st, word, meta, phase } = overlay;
    const tagSpans = tags.map((el) => el.querySelector('span'));
    let shownWord = '';
    let wordSwapTimer: number | null = null;
    const v = new THREE.Vector3();
    const tmp = new THREE.Color();
    const stateAnchor = new THREE.Vector3(0, RING_Y - 0.05, RING_R);
    const curPos = new THREE.Vector3();
    const curLook = new THREE.Vector3();
    const tgtPos = new THREE.Vector3();
    const tgtLook = new THREE.Vector3();
    let cameraInitialized = false;

    function project(p: THREE.Vector3): [number, number, boolean] {
      v.copy(p).project(camera);
      const behind = v.z > 1;
      return [((v.x + 1) / 2) * stage.clientWidth, ((1 - v.y) / 2) * stage.clientHeight, behind];
    }

    function update(S: SceneState, dt: number): void {
      const t = S.t;
      const T = S.cycle * CYCLE + t;

      S.order.forEach((src, k) => {
        const r0 = REP[k];
        const key = S.reports[src];
        const p = pulses[src];
        const prog = (t - r0) / TRAVEL;
        const live = prog > 0 && prog < 1.35;
        p.mat.uniforms.uHead.value = live
          ? outCubic(Math.min(1, prog)) * 1.0 + (prog > 1 ? (prog - 1) * 1.2 : 0)
          : -1;
        (p.mat.uniforms.uColor.value as THREE.Color).copy(COL[key]);
        p.head.visible = prog > 0 && prog < 0.97;
        if (p.head.visible && p.curve) {
          p.head.position.copy(p.curve.getPoint(outCubic(prog)));
          p.head.material.color.copy(COL[key]).multiplyScalar(6);
        }
        // source light: flare on report, then a steady residual glow
        const since = t - r0;
        const reported = since >= 0;
        const flare = reported ? 1.4 + 3.2 * Math.exp(-since * 2.2) : 0;
        mono[src].haloMat.color
          .copy(reported ? COL[key] : COL.idle)
          .multiplyScalar(reported ? flare : 0.75);
        const span = tagSpans[src];
        if (span) {
          span.textContent = reported ? LABEL[key] : TR.watchers.waiting;
          span.style.color = reported ? CSS[key] : '';
        }
      });

      // segment locks
      let m = 0;
      S.order.forEach((src, k) => {
        const key = S.reports[src];
        const arriveAt = REP[k] + TRAVEL;
        if (key !== S.to) return;
        const seg = segs[m++];
        const lt = (t - arriveAt) / 0.5;
        const on = t >= arriveAt && !S.done;
        seg.material.emissive.copy(on ? COL[S.to] : tmp.set(0));
        seg.material.emissiveIntensity = on ? 2.2 + 3 * Math.exp(-(t - arriveAt) * 3) : 0;
        seg.position.y = RING_Y + (on ? (1 - outBack(lt)) * 0.22 : 0);
      });
      segs.slice(m).forEach((seg) => {
        seg.material.emissiveIntensity = 0;
        seg.position.y = RING_Y;
      });

      // challenge window
      const cw = challengeWindow(t);
      const inWin = cw.inWin;
      const wfrac = cw.frac;
      shellMat.uniforms.uI.value = inWin
        ? 0.9 * ease((t - PROP) / 0.5) * (0.85 + 0.15 * Math.sin(T * 5))
        : t >= FIN && t < FIN + 0.5
          ? 0.9 * (1 - (t - FIN) / 0.5)
          : 0;
      shell.scale.setScalar(t >= FIN && t < FIN + 0.5 ? 1 - 0.7 * ease((t - FIN) / 0.5) : 1);
      setTimer(wfrac, inWin);

      // core: collapse, then re-crystallise in the new state
      const ft = (t - FIN) / 1.6;
      let sc = 1;
      if (ft > 0 && ft < 1) {
        sc = ft < 0.35 ? 1 - 0.5 * ease(ft / 0.35) : 0.5 + 0.5 * outBack((ft - 0.35) / 0.65);
      }
      core.scale.setScalar(sc);
      const key = t >= FIN + 0.56 ? S.to : S.from;
      const k = isStatic ? 1 : 0.12;
      crystalMat.attenuationColor.lerp(COL[key], k);
      crystalMat.emissive.lerp(COL[key], k);
      const flash = ft > 0.3 && ft < 0.8 ? Math.sin(((ft - 0.3) / 0.5) * Math.PI) : 0;
      crystalMat.emissiveIntensity = 0.06 + 0.45 * flash;
      glow.color.lerp(COL[key], k);
      aura.material.color.lerp(COL[key], k);
      glow.intensity = 7 + (inWin ? 2 * Math.sin(T * 5) : 0) + 30 * flash;
      aura.material.opacity = 0.42 + 0.5 * flash;
      crystal.rotation.y = T * 0.22;
      crystal.rotation.z = Math.sin(T * 0.35) * 0.05;
      core.position.y = CORE_Y + Math.sin(T * 0.9) * 0.06;

      // ripple across the mirror at finalize
      const rt2 = (t - (FIN + 0.5)) / 2.2;
      ripple.visible = rt2 > 0 && rt2 < 1;
      if (ripple.visible) {
        ripple.scale.setScalar(1.2 + 11 * outCubic(rt2));
        rippleMat.color.copy(COL[S.to]).multiplyScalar(3);
        rippleMat.opacity = (1 - rt2) * 0.9;
      }

      // camera
      const narrow = isNarrow();
      const targetPose = customPose ?? getHeroPose(narrow);
      tgtPos.set(targetPose.pos[0], targetPose.pos[1], targetPose.pos[2]);
      tgtLook.set(targetPose.look[0], targetPose.look[1], targetPose.look[2]);

      if (!cameraInitialized || snapNextCamera || reduce) {
        curPos.copy(tgtPos);
        curLook.copy(tgtLook);
        cameraInitialized = true;
        snapNextCamera = false;
      } else {
        const damp = 1 - Math.exp(-dt * 9.0);
        curPos.lerp(tgtPos, damp);
        curLook.lerp(tgtLook, damp);
      }

      const dolly = reduce
        ? 0
        : ft > 0 && ft < 2
          ? Math.sin(Math.min(1, ft / 1.2) * Math.PI) * 0.8
          : 0;
      const ang = reduce ? 0 : Math.sin(T * 0.11) * (narrow ? SWAY.narrow : SWAY.wide);
      const dx = curPos.x - curLook.x;
      const dz = curPos.z - curLook.z;
      const horizDist = Math.hypot(dx, dz);
      const scale = horizDist > 0.001 ? Math.max(1.0, horizDist - dolly) / horizDist : 1;
      const sdx = dx * scale;
      const sdz = dz * scale;
      const cosA = Math.cos(ang);
      const sinA = Math.sin(ang);
      camera.position.set(
        curLook.x + sdx * cosA + sdz * sinA,
        curPos.y,
        curLook.z - sdx * sinA + sdz * cosA,
      );
      camera.lookAt(curLook.x, curLook.y, curLook.z);
      camera.updateMatrixWorld();
      fitPlate(ang);
      mirrorMat.uniforms.uTime.value = T;

      // overlays
      const stageW = stage.clientWidth;
      const stageH = stage.clientHeight;
      const cardRight = Math.min(440, stageW - 118) + 78;
      mono.forEach((m2, i) => {
        const [x, y, behind] = project(m2.top);
        const tagW = tags[i].offsetWidth;
        const tagH = tags[i].offsetHeight;
        const half = tagW / 2 + 8;
        const clampedX = Math.min(Math.max(x, half), stageW - half);
        const overlapsDesktopCard =
          storyLayout &&
          !narrow &&
          clampedX - tagW / 2 < cardRight + 8 &&
          clampedX + tagW / 2 > 70 &&
          y > stageH * 0.22 &&
          y - tagH - 8 < stageH * 0.78;
        if (
          behind ||
          overlapsDesktopCard ||
          (storyLayout && (x < 0 || x > stageW || y - tagH - 8 < 4 || y > stageH))
        ) {
          tags[i].style.visibility = 'hidden';
          return;
        }
        tags[i].style.visibility = '';
        tags[i].style.left = `${clampedX}px`;
        tags[i].style.top = `${y}px`;
      });

      const w = LABEL[S.cur];
      if (w !== shownWord) {
        if (wordSwapTimer !== null) {
          window.clearTimeout(wordSwapTimer);
          wordSwapTimer = null;
        }
        if (!shownWord || isStatic) {
          word.classList.remove('swap');
          word.textContent = w;
          word.style.color = CSS[S.cur];
        } else {
          word.classList.add('swap');
          const nextColor = CSS[S.cur];
          wordSwapTimer = window.setTimeout(() => {
            wordSwapTimer = null;
            if (disposed) return;
            word.textContent = w;
            word.style.color = nextColor;
            word.classList.remove('swap');
          }, 220);
        }
        shownWord = w;
      }

      meta.textContent = TR.state.meta(S.version, S.done ? finalizedTxShort(S.cycle) : undefined);
      const nMatch = S.order.reduce(
        (a, src, kk) => a + (S.reports[src] === S.to && t >= REP[kk] + TRAVEL ? 1 : 0),
        0,
      );
      if (inWin) {
        phase.textContent = TR.state.phaseProposal(LABEL[S.to], cw.remainingSeconds);
        phase.style.color = CSS.amb;
      } else if (S.done) {
        phase.textContent = TR.state.phaseFinalized;
        phase.style.color = CSS[S.to];
      } else {
        phase.textContent = TR.state.phaseQuorum(nMatch, 2);
        phase.style.color = '';
      }

      {
        const [rawX, rawY] = project(stateAnchor);
        let sx = rawX;
        let sy = rawY;
        if (storyLayout) {
          const stW = st.offsetWidth;
          const stH = st.offsetHeight;
          const halfW = stW / 2;
          if (narrow) {
            sx = stageW / 2;
            const mobileCardReserve = Math.round(stageH * 0.46) + 28;
            const maxTop = Math.max(16, stageH - mobileCardReserve - stH - 10);
            sy = Math.min(Math.max(sy, 16), maxTop);
          } else {
            const minLeft = cardRight + 24 + halfW;
            const maxLeft = stageW - 24 - halfW;
            sx = minLeft <= maxLeft ? Math.min(Math.max(sx, minLeft), maxLeft) : stageW / 2;
            const maxTop = Math.max(24, stageH - stH - 36);
            sy = Math.min(Math.max(sy, 24), maxTop);
          }
        }
        st.style.left = `${sx}px`;
        st.style.top = `${sy}px`;
      }
      film.uniforms.uTime.value = T;
    }

    function resize(): void {
      const w = stage.clientWidth;
      const h = stage.clientHeight;
      if (w === 0 || h === 0) return;
      const dpr = renderer.getPixelRatio();
      renderer.setSize(w, h, false);
      composer.setSize(w, h);
      bloom.setSize((w * dpr) / 2, (h * dpr) / 2);
      (film.uniforms.uRes.value as THREE.Vector2).set(w * dpr, h * dpr);
      mirror.getRenderTarget().setSize(Math.round(w * dpr * 0.6), Math.round(h * dpr * 0.6));
      camera.aspect = w / h;
      const prevNarrow = layoutNarrow;
      layout(w < 760);
      if (prevNarrow !== null && prevNarrow !== layoutNarrow && customPose === null) {
        snapNextCamera = true;
      }
      plateSel = w / h >= 1 ? PLATES[0] : PLATES[1];
      plateMat.uniforms.tMap.value = plateSel.tex;
      camera.fov = w < 760 ? 52 : 38;
      if (w < 760) {
        const d = Math.round(h * 0.17);
        camera.setViewOffset(w, h + 2 * d, 0, 2 * d, w, h);
      } else {
        camera.clearViewOffset();
      }
      camera.updateProjectionMatrix();
    }

    const resizeObserver = new ResizeObserver(resize);
    resizeObserver.observe(stage);
    resize();

    let rafId: number | null = null;
    let lastFrameNow = performance.now();
    let isTabHidden = document.hidden;
    let isOnScreen = true;
    let pausedAt: number | null = null;

    function shouldAnimate(): boolean {
      return isReady && !disposed && !isStatic && !isTabHidden && isOnScreen;
    }

    function stopLoop(): void {
      if (rafId !== null) {
        cancelAnimationFrame(rafId);
        rafId = null;
      }
      if (pausedAt === null) {
        pausedAt = performance.now();
      }
    }

    function startLoop(): void {
      if (!shouldAnimate() || rafId !== null) return;
      const now = performance.now();
      if (pausedAt !== null && driver.mode === 'loop') {
        t0 += now - pausedAt;
      }
      pausedAt = null;
      lastFrameNow = now;
      rafId = requestAnimationFrame(frame);
    }

    requestWake = startLoop;

    const onVisibilityChange = (): void => {
      isTabHidden = document.hidden;
      if (isTabHidden) {
        stopLoop();
      } else {
        startLoop();
      }
    };
    document.addEventListener('visibilitychange', onVisibilityChange);

    const intersectionObserver = new IntersectionObserver(
      (entries) => {
        const entry = entries[0];
        if (!entry) return;
        isOnScreen = entry.isIntersecting;
        if (isOnScreen) {
          startLoop();
        } else {
          stopLoop();
        }
      },
      { threshold: 0 },
    );
    intersectionObserver.observe(canvas);

    function frame(now: number): void {
      if (disposed) return;
      rafId = null;
      const dt = Math.min(0.05, Math.max(0, (now - lastFrameNow) / 1000));
      lastFrameNow = now;
      const T =
        debugTime !== undefined
          ? debugTime
          : driver.mode === 'scrub'
            ? driver.T
            : (now - t0) / 1000;
      lastRenderedT = T;
      update(scenario(T), dt);
      composer.render();
      if (isStatic) {
        document.body.dataset.ready = '1';
        onReady?.();
      } else if (shouldAnimate()) {
        rafId = requestAnimationFrame(frame);
      }
    }

    cleanupResources = () => {
      stopLoop();
      requestWake = null;
      document.removeEventListener('visibilitychange', onVisibilityChange);
      intersectionObserver.disconnect();
      if (wordSwapTimer !== null) {
        window.clearTimeout(wordSwapTimer);
        wordSwapTimer = null;
      }
      if (fadeTimer !== null) {
        window.clearTimeout(fadeTimer);
        fadeTimer = null;
      }
      canvas.style.transition = '';
      canvas.style.opacity = '';
      resizeObserver.disconnect();
      canvas.classList.remove('on');
      delete document.body.dataset.ready;

      if (timerArc) {
        core.remove(timerArc);
        timerArc.geometry.dispose();
        timerArc = null;
      }

      composer.dispose();
      bloom.dispose();
      outputPass.dispose();
      film.dispose();
      rt.dispose();

      mirror.dispose();
      mirrorGeo.dispose();
      mirrorMat.dispose();

      plateGeo.dispose();
      plateMat.dispose();
      plateWide.dispose();
      plateTall.dispose();
      envTex.dispose();
      envRT.dispose();
      crystalEnvRT.dispose();
      pmrem.dispose();

      blobTex.dispose();
      auraTex.dispose();

      stone.dispose();
      chrome.dispose();
      crystalMat.dispose();
      crystalGeo.dispose();
      auraMat.dispose();
      shellGeo.dispose();
      shellMat.dispose();
      timerMat.dispose();
      rippleGeo.dispose();
      rippleMat.dispose();

      ringGeo.dispose();
      ringShadow.geometry.dispose();
      ringShadow.material.dispose();

      for (const item of mono) {
        item.body.geometry.dispose();
        item.seam.geometry.dispose();
        item.haloMat.dispose();
        item.shadow.geometry.dispose();
        item.shadow.material.dispose();
      }

      for (const seg of segs) {
        seg.geometry.dispose();
        seg.material.dispose();
      }

      for (const pulse of pulses) {
        pulse.streak.geometry.dispose();
        pulse.mat.dispose();
        pulse.path.geometry.dispose();
        pulse.path.material.dispose();
        pulse.head.geometry.dispose();
        pulse.head.material.dispose();
      }

      renderer.dispose();
    };

    await document.fonts.ready;
    if (disposed) return;

    isReady = true;
    canvas.classList.add('on');
    if (isStatic) {
      rafId = requestAnimationFrame(frame);
    } else {
      startLoop();
    }
  };

  void init();

  return {
    setDriver(next: SceneDriver) {
      if (disposed) return;
      const prevMode = driver.mode;
      if (next.mode === 'scrub') {
        driver = { mode: 'scrub', T: clampScrubT(next.T) };
      } else {
        if (prevMode === 'scrub') {
          t0 = performance.now() - lastRenderedT * 1000;
        }
        driver = { mode: 'loop' };
      }
      requestWake?.();
    },
    setCamera(pose: CameraPose | null, cameraOpts?: SetCameraOptions) {
      if (disposed) return;
      const narrow = stage.clientWidth < 760;
      const prevEffective = customPose ?? getHeroPose(narrow);
      const nextPose: CameraPose | null = pose
        ? {
            pos: [pose.pos[0], pose.pos[1], pose.pos[2]],
            look: [pose.look[0], pose.look[1], pose.look[2]],
          }
        : null;
      const nextEffective = nextPose ?? getHeroPose(narrow);
      customPose = nextPose;
      if (cameraOpts?.snap) {
        snapNextCamera = true;
      } else if (reduce && isReady && poseDeltaSq(prevEffective, nextEffective) > 0.0025) {
        snapNextCamera = true;
        triggerReducedMotionCrossfade();
      }
      requestWake?.();
    },
    setStoryLayout(inStory: boolean) {
      if (disposed) return;
      storyLayout = inStory;
    },
    restart() {
      t0 = performance.now() - 200;
      requestWake?.();
    },
    dispose() {
      if (disposed) return;
      disposed = true;
      if (cleanupResources) {
        cleanupResources();
        cleanupResources = null;
      }
    },
  };
}
