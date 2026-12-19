import type { OutcomeKey, SceneState } from './types';

export const CYCLE = 16;
export const REP: readonly [number, number, number] = [1.0, 2.4, 3.8];
export const TRAVEL = 1.2;
export const PROP = 5.4;
export const WIN = 6.0;
export const FIN = 11.6;

export const ease = (t: number): number => (t < 0 ? 0 : t > 1 ? 1 : t * t * (3 - 2 * t));

export const outCubic = (t: number): number => {
  const clamped = Math.min(1, Math.max(0, t));
  return 1 - Math.pow(1 - clamped, 3);
};

export const outBack = (t: number): number => {
  const clamped = Math.min(1, Math.max(0, t));
  const c = 1.4;
  return 1 + (c + 1) * Math.pow(clamped - 1, 3) + c * Math.pow(clamped - 1, 2);
};

export const hex = (seed: number): string => {
  let h = '0x';
  let x = seed * 9301 + 49297;
  for (let i = 0; i < 64; i++) {
    x = (x * 9301 + 49297) % 233280;
    h += '0123456789abcdef'[x % 16];
  }
  return h;
};

export const short = (h: string): string => h.slice(0, 6) + '…' + h.slice(-4);

export interface ChallengeWindowState {
  inWin: boolean;
  frac: number;
  remainingSeconds: number;
}

export function challengeWindow(t: number): ChallengeWindowState {
  const inWin = t >= PROP && t < FIN;
  const frac = Math.min(1, Math.max(0, (t - PROP) / WIN));
  const remainingSeconds = Math.ceil(30 * (1 - frac));
  return { inWin, frac, remainingSeconds };
}

export function finalizedTxShort(cycle: number): string {
  return short(hex(cycle * 10 + 6));
}

export function scenario(T: number): SceneState {
  const cycle = Math.floor(T / CYCLE);
  const t = T - cycle * CYCLE;
  const from: OutcomeKey = cycle % 2 === 0 ? 'ok' : 'off';
  const to: OutcomeKey = from === 'ok' ? 'off' : 'ok';
  const reports: [OutcomeKey, OutcomeKey, OutcomeKey] =
    to === 'off' ? ['off', 'off', 'ok'] : ['ok', 'off', 'ok'];
  const order: [number, number, number] = to === 'off' ? [0, 2, 1] : [1, 0, 2];
  const done = t >= FIN + 0.6;
  return {
    cycle,
    t,
    from,
    to,
    reports,
    order,
    done,
    cur: done ? to : from,
    version: 4 + cycle + (done ? 1 : 0),
  };
}
