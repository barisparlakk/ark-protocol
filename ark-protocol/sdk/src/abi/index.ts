// Generated from abi/*.json — do not edit by hand.
// Run `pnpm --filter @ark-protocol/sdk gen:abi` to regenerate.

export { arkEvidenceAbi } from './ArkEvidence.js';
export { arkHubAbi } from './ArkHub.js';
export { arkRegistryAbi } from './ArkRegistry.js';
export { arkStateEngineAbi } from './ArkStateEngine.js';

import { arkEvidenceAbi } from './ArkEvidence.js';
import { arkHubAbi } from './ArkHub.js';
import { arkRegistryAbi } from './ArkRegistry.js';
import { arkStateEngineAbi } from './ArkStateEngine.js';

export const arkAbis = {
  ArkEvidence: arkEvidenceAbi,
  ArkHub: arkHubAbi,
  ArkRegistry: arkRegistryAbi,
  ArkStateEngine: arkStateEngineAbi,
} as const;

export type ArkContractName = keyof typeof arkAbis;
