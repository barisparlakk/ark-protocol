import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

import {
  arkAbis,
  arkEvidenceAbi,
  arkHubAbi,
  arkRegistryAbi,
  arkStateEngineAbi,
} from '../../src/abi/index.js';

const here = dirname(fileURLToPath(import.meta.url));
const abiDir = resolve(here, '../../../abi');

describe('ABI v1 drift check', () => {
  it('matches every frozen JSON file in abi/ with zero drift', () => {
    const jsonFiles = readdirSync(abiDir)
      .filter((name) => name.endsWith('.json'))
      .sort((a, b) => a.localeCompare(b));

    const expectedContracts = jsonFiles.map((file) => file.replace(/\.json$/, ''));
    expect(Object.keys(arkAbis).sort()).toEqual(expectedContracts);

    for (const file of jsonFiles) {
      const contractName = file.replace(/\.json$/, '') as keyof typeof arkAbis;
      const parsed = JSON.parse(readFileSync(join(abiDir, file), 'utf8'));
      expect(arkAbis[contractName]).toEqual(parsed);
    }
  });

  it('exports the four expected v1 contract ABIs as readonly arrays', () => {
    expect(Array.isArray(arkRegistryAbi)).toBe(true);
    expect(Array.isArray(arkEvidenceAbi)).toBe(true);
    expect(Array.isArray(arkStateEngineAbi)).toBe(true);
    expect(Array.isArray(arkHubAbi)).toBe(true);
    expect(arkRegistryAbi.length).toBeGreaterThan(0);
    expect(arkEvidenceAbi.length).toBeGreaterThan(0);
    expect(arkStateEngineAbi.length).toBeGreaterThan(0);
    expect(arkHubAbi.length).toBeGreaterThan(0);
  });
});
