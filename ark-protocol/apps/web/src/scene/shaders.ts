import * as THREE from 'three';

export const PLATE_VERTEX_SHADER =
  'varying vec2 vUv; void main(){ vUv = position.xy * 0.5 + 0.5; gl_Position = vec4(position.xy, 0.9999, 1.0); }';

export const PLATE_FRAGMENT_SHADER =
  'uniform sampler2D tMap; uniform vec2 uAnchorS, uAnchorP, uScale; uniform float uExposure; varying vec2 vUv; void main(){ vec2 p = uAnchorP + (vUv - uAnchorS) * uScale; gl_FragColor = vec4(texture2D(tMap, p).rgb * uExposure, 1.0); }';

export const SHELL_VERTEX_SHADER =
  'varying vec3 vN; varying vec3 vV; void main(){ vec4 mv = modelViewMatrix*vec4(position,1.); vN = normalize(normalMatrix*normal); vV = normalize(-mv.xyz); gl_Position = projectionMatrix*mv; }';

export const SHELL_FRAGMENT_SHADER =
  'uniform vec3 uColor; uniform float uI; varying vec3 vN; varying vec3 vV; void main(){ float f = pow(1.0 - abs(dot(normalize(vN), normalize(vV))), 2.6); gl_FragColor = vec4(uColor * f * uI * 2.2, f * uI); }';

export const STREAK_VERTEX_SHADER =
  'varying vec2 vUv; void main(){ vUv = uv; gl_Position = projectionMatrix*modelViewMatrix*vec4(position,1.); }';

export const STREAK_FRAGMENT_SHADER =
  'uniform float uHead, uLen, uI; uniform vec3 uColor; varying vec2 vUv; void main(){ float u = vUv.x; float a = smoothstep(uHead - uLen, uHead, u) * (1.0 - smoothstep(uHead, uHead + 0.01, u)); a = a * a; gl_FragColor = vec4(uColor * a * uI, a); }';

export const WaterShader = {
  name: 'ArkWater',
  uniforms: {
    color: { value: null },
    tDiffuse: { value: null },
    textureMatrix: { value: null },
    uTime: { value: 0 },
    uStrength: { value: 0.72 },
  },
  vertexShader:
    'uniform mat4 textureMatrix; varying vec4 vUv; varying vec3 vW; void main(){ vUv = textureMatrix * vec4(position, 1.0); vW = (modelMatrix * vec4(position, 1.0)).xyz; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }',
  fragmentShader: `uniform vec3 color; uniform sampler2D tDiffuse; uniform float uTime, uStrength; varying vec4 vUv; varying vec3 vW;
    void main(){
      vec2 w = vec2(sin(vW.z * 5.0 + uTime * 0.8) + 0.5 * sin(vW.x * 3.3 - uTime * 0.6), 0.6 * sin(vW.z * 7.0 - uTime * 1.1)) * 0.0016;
      float far = smoothstep(4.0, 30.0, -vW.z + 12.0); vec4 uv = vUv; uv.xy += w * mix(0.35, 1.0, far) * 0.45 * uv.w;
      vec4 r = texture2DProj(tDiffuse, uv);
      float k = uStrength;
      gl_FragColor = vec4(r.rgb * color * k, r.a * k); // premultiplied over the photo
    }`,
};

export function createFilmShader() {
  return {
    uniforms: {
      tDiffuse: { value: null },
      uTime: { value: 0 },
      uRes: { value: new THREE.Vector2(1, 1) },
    },
    vertexShader:
      'varying vec2 vUv; void main(){ vUv = uv; gl_Position = projectionMatrix*modelViewMatrix*vec4(position,1.); }',
    fragmentShader: `uniform sampler2D tDiffuse; uniform float uTime; uniform vec2 uRes; varying vec2 vUv;
    float hash(vec2 p){ p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    void main(){
      vec2 d = vUv - 0.5; float r2 = dot(d, d);
      float ca = 0.006 * r2;
      vec3 c = vec3(texture2D(tDiffuse, vUv + d * ca).r, texture2D(tDiffuse, vUv).g, texture2D(tDiffuse, vUv - d * ca).b);
      float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
      c = mix(vec3(l), c, 0.96);                                  // a touch less saturated
      c *= vec3(0.95, 1.0, 0.985);                                 // teal cast
      c = mix(c, c * vec3(1.05, 1.02, 0.92), smoothstep(0.45, 1.0, l)); // warm highlights
      c = mix(vec3(0.02, 0.028, 0.03), vec3(0.99), c);             // lifted blacks, soft whites
      c *= mix(1.0, 0.9, smoothstep(0.12, 0.6, r2 * 1.6));         // light vignette
      vec2 gp = floor(vUv * uRes / 1.4);
      float g = hash(gp + fract(uTime * 7.13) * 91.7) - 0.5;
      c += g * (0.05 - 0.02 * l);                                  // fine grain, matched to the plate
      gl_FragColor = vec4(c, 1.0);
    }`,
  };
}
