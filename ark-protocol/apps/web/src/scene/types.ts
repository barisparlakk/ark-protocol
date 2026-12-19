export type OutcomeKey = 'ok' | 'off';

export type SceneDriver = { mode: 'loop' } | { mode: 'scrub'; T: number };

export interface CameraPose {
  pos: readonly [number, number, number];
  look: readonly [number, number, number];
}

export interface SetCameraOptions {
  snap?: boolean;
}

export interface SceneState {
  cycle: number;
  t: number;
  from: OutcomeKey;
  to: OutcomeKey;
  reports: [OutcomeKey, OutcomeKey, OutcomeKey];
  order: [number, number, number];
  done: boolean;
  cur: OutcomeKey;
  version: number;
}

export interface OverlayRefs {
  tags: readonly [HTMLElement, HTMLElement, HTMLElement];
  state: HTMLElement;
  word: HTMLElement;
  meta: HTMLElement;
  phase: HTMLElement;
}

export interface ArkSceneOptions {
  canvas: HTMLCanvasElement;
  stage: HTMLElement;
  overlay: OverlayRefs;
  debugTime?: number;
  initialDriver?: SceneDriver;
  initialCamera?: CameraPose;
  initialStoryLayout?: boolean;
  staticFrame?: boolean;
  onReady?: () => void;
}

export interface ArkSceneHandle {
  setDriver(driver: SceneDriver): void;
  setCamera(pose: CameraPose | null, opts?: SetCameraOptions): void;
  setStoryLayout(inStory: boolean): void;
  dispose(): void;
  restart(): void;
}
