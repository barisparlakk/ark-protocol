export type OutcomeKey = 'ok' | 'off';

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
}

export interface ArkSceneHandle {
  dispose(): void;
  restart(): void;
}
