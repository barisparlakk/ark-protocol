import { ease } from '../../scene/scenario';
import type { CameraPose } from '../../scene/types';

export type StorySectionNumber = 2 | 3 | 4 | 5;

export interface StoryStepConfig {
  readonly step: StorySectionNumber;
  readonly id: string;
  readonly tStart: number;
  readonly tEnd: number;
  readonly wide: CameraPose;
  readonly narrow: CameraPose;
}

export const HERO_POSE_WIDE: CameraPose = {
  pos: [0, 1.45, 12.2],
  look: [0, 1.25, 0],
};

export const HERO_POSE_NARROW: CameraPose = {
  pos: [0, 1.9, 16.5],
  look: [0, 1.6, 0],
};

// Narrow section-2 camera: wide offset from monolith A (-4.4, 1.6, -2.0) to (-1.9, 1.7, 3.8)
// is (+2.5, +0.1, +5.8). Scaling x/z by 1.35 gives (+3.375, +0.1, +7.83) around narrow
// monolith A (-2.35, 1.6, -1.6) => pos (1.025, 1.7, 6.23).
export const STORY_STEPS: readonly StoryStepConfig[] = [
  {
    step: 2,
    id: 'kanit',
    tStart: 0.8,
    tEnd: 5.0,
    wide: { pos: [-1.9, 1.7, 3.8], look: [-4.4, 1.6, -2.0] },
    narrow: { pos: [1.025, 1.7, 6.23], look: [-2.35, 1.6, -1.6] },
  },
  {
    step: 3,
    id: 'politika',
    tStart: 5.0,
    tEnd: 6.2,
    wide: { pos: [0, 2.6, 8.0], look: [0, 1.6, 0] },
    narrow: { pos: [0, 3.0, 10.4], look: [0, 1.6, 0] },
  },
  {
    step: 4,
    id: 'itiraz',
    tStart: 6.2,
    tEnd: 11.4,
    wide: { pos: [1.2, 2.9, 6.2], look: [0, 2.7, 0] },
    narrow: { pos: [1.0, 3.0, 8.6], look: [0, 2.6, 0] },
  },
  {
    step: 5,
    id: 'kesinlesme',
    tStart: 11.4,
    tEnd: 14.0,
    wide: { pos: [0, 1.6, 9.5], look: [0, 1.9, 0] },
    narrow: { pos: [0, 1.9, 13.0], look: [0, 1.8, 0] },
  },
] as const;

export function lerpPose(a: CameraPose, b: CameraPose, t: number): CameraPose {
  const u = Math.min(1, Math.max(0, t));
  return {
    pos: [
      a.pos[0] + (b.pos[0] - a.pos[0]) * u,
      a.pos[1] + (b.pos[1] - a.pos[1]) * u,
      a.pos[2] + (b.pos[2] - a.pos[2]) * u,
    ],
    look: [
      a.look[0] + (b.look[0] - a.look[0]) * u,
      a.look[1] + (b.look[1] - a.look[1]) * u,
      a.look[2] + (b.look[2] - a.look[2]) * u,
    ],
  };
}

export function getStepPose(stepIndex: number, narrow: boolean): CameraPose {
  const cfg = STORY_STEPS[Math.min(STORY_STEPS.length - 1, Math.max(0, stepIndex))];
  return narrow ? cfg.narrow : cfg.wide;
}

export function evaluateStep(
  stepIndex: number,
  p: number,
  narrow: boolean,
  reducedMotion: boolean,
): { T: number; pose: CameraPose } {
  const clampedP = Math.min(1, Math.max(0, p));
  const cfg = STORY_STEPS[stepIndex];
  const T = cfg.tStart + clampedP * (cfg.tEnd - cfg.tStart);
  const currentPose = getStepPose(stepIndex, narrow);

  if (reducedMotion) {
    return { T, pose: currentPose };
  }

  const blendBand = 0.15;
  if (clampedP > 1 - blendBand && stepIndex < STORY_STEPS.length - 1) {
    const nextPose = getStepPose(stepIndex + 1, narrow);
    const u = ease((clampedP - (1 - blendBand)) / (blendBand * 2));
    return { T, pose: lerpPose(currentPose, nextPose, u) };
  }
  if (clampedP < blendBand && stepIndex > 0) {
    const prevPose = getStepPose(stepIndex - 1, narrow);
    const u = ease((clampedP + blendBand) / (blendBand * 2));
    return { T, pose: lerpPose(prevPose, currentPose, u) };
  }
  return { T, pose: currentPose };
}

export type DebugMode =
  | { kind: 'none' }
  | { kind: 'hero'; t: number }
  | { kind: 'story'; step: StorySectionNumber; p: number };

export function readDebugMode(): DebugMode {
  const qs = new URLSearchParams(window.location.search);
  if (qs.has('s')) {
    const rawStep = Number.parseInt(qs.get('s') ?? '', 10);
    if (rawStep === 2 || rawStep === 3 || rawStep === 4 || rawStep === 5) {
      const rawP = qs.has('p') ? Number.parseFloat(qs.get('p') ?? '') : 0.5;
      const p = Number.isNaN(rawP) ? 0.5 : Math.min(1, Math.max(0, rawP));
      return { kind: 'story', step: rawStep, p };
    }
  }
  if (typeof window.DEBUG_T === 'number' && !Number.isNaN(window.DEBUG_T)) {
    return { kind: 'hero', t: window.DEBUG_T };
  }
  if (qs.has('t')) {
    const parsed = Number.parseFloat(qs.get('t') ?? '');
    if (!Number.isNaN(parsed)) {
      return { kind: 'hero', t: parsed };
    }
  }
  return { kind: 'none' };
}
