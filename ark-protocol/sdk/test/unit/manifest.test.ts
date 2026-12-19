import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { keccak256, toBytes } from 'viem';
import { describe, expect, it } from 'vitest';

import {
  ArkManifestError,
  MANIFEST_SCHEMA_PATH,
  isArkManifest,
  loadManifest,
} from '../../src/index.js';

const here = dirname(fileURLToPath(import.meta.url));
const exampleManifestPath = resolve(here, '../../../deployments/31337.example.json');
const exampleManifestJson = readFileSync(exampleManifestPath, 'utf8');
const exampleManifestObj = JSON.parse(exampleManifestJson) as Record<string, unknown>;

function cloneExample(): Record<string, unknown> {
  return JSON.parse(exampleManifestJson) as Record<string, unknown>;
}

describe('manifest guards and loader', () => {
  it('loads and validates deployments/31337.example.json (string and object)', () => {
    expect(MANIFEST_SCHEMA_PATH).toBe('deployments/manifest.schema.json');
    expect(isArkManifest(exampleManifestObj)).toBe(true);

    const loaded = loadManifest(exampleManifestJson);
    expect(loaded.chainId).toBe(31337);
    expect(loaded.status).toBe('local-anvil');
    expect(loaded.addresses).toEqual({
      registry: '0x5FbDB2315678afecb367f032d93F642f64180aa3',
      evidence: '0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512',
      stateEngine: '0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0',
      hub: '0xCf7Ed3AccA5a467e9e704C703E8D87F634fB0Fc9',
    });

    expect(loaded.demo).toBeDefined();
    expect(loaded.demo?.subjectId).toBe(
      '0x5290f0176dc6bbb44d3d290dddfa1c4d5f9adad189427d95d68452d9c57cf87a',
    );
    expect(loaded.demo?.states.OFFLINE).toBe(keccak256(toBytes('OFFLINE')));
    expect(loaded.demo?.states.HEALTHY).toBe(keccak256(toBytes('HEALTHY')));
    expect(loaded.demo?.initialStateId).toBe(keccak256(toBytes('UNKNOWN')));
    expect(Object.keys(loaded.demo?.sources ?? {}).sort()).toEqual([
      'monitor-1',
      'monitor-2',
      'monitor-3',
    ]);
  });

  it('accepts a valid simulated manifest without finalized-only fields', () => {
    const simulated = {
      manifestVersion: 2,
      status: 'simulated',
      chainId: 10143,
      deployer: '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266',
      owners: {
        registry: '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266',
        hub: '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266',
        pendingOwner: '0x0000000000000000000000000000000000000000',
      },
      contracts: {
        ArkRegistry: {
          address: '0x5FbDB2315678afecb367f032d93F642f64180aa3',
          runtimeCodehash: `0x${'a'.repeat(64)}`,
        },
        ArkEvidence: {
          address: '0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512',
          runtimeCodehash: `0x${'b'.repeat(64)}`,
        },
        ArkStateEngine: {
          address: '0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0',
          runtimeCodehash: `0x${'c'.repeat(64)}`,
        },
        ArkHub: {
          address: '0xCf7Ed3AccA5a467e9e704C703E8D87F634fB0Fc9',
          runtimeCodehash: `0x${'d'.repeat(64)}`,
        },
      },
      simulatedAt: 1_797_677_903,
    };

    const loaded = loadManifest(simulated);
    expect(loaded.status).toBe('simulated');
    expect(loaded.demo).toBeUndefined();
    expect(loaded.chainId).toBe(10143);
  });

  it('accepts a valid broadcast manifest on a non-31337 chain', () => {
    const broadcast = cloneExample();
    broadcast.status = 'broadcast';
    broadcast.chainId = 10143;
    broadcast.rpcAlias = 'monad_testnet';
    delete broadcast.demo;

    const loaded = loadManifest(broadcast);
    expect(loaded.status).toBe('broadcast');
    expect(loaded.chainId).toBe(10143);
    expect(loaded.demo).toBeUndefined();
  });

  it('rejects invalid manifest shapes with ArkManifestError', () => {
    // Bad JSON
    expect(() => loadManifest('{not-json')).toThrow(ArkManifestError);

    // Wrong manifestVersion
    const badVersion = cloneExample();
    badVersion.manifestVersion = 1;
    expect(() => loadManifest(badVersion)).toThrow(ArkManifestError);
    expect(isArkManifest(badVersion)).toBe(false);

    // local-anvil with non-31337 chainId
    const badLocalChain = cloneExample();
    badLocalChain.chainId = 1;
    expect(() => loadManifest(badLocalChain)).toThrow(ArkManifestError);

    // broadcast with 31337 chainId
    const badBroadcastChain = cloneExample();
    badBroadcastChain.status = 'broadcast';
    expect(() => loadManifest(badBroadcastChain)).toThrow(ArkManifestError);

    // Unexpected extra property
    const extraProp = cloneExample();
    extraProp.unexpectedField = true;
    expect(() => loadManifest(extraProp)).toThrow(ArkManifestError);

    // Simulated manifest containing wiring or demo
    const simWithWiring = cloneExample();
    simWithWiring.status = 'simulated';
    expect(() => loadManifest(simWithWiring)).toThrow(ArkManifestError);

    // Invalid address
    const badAddr = cloneExample();
    badAddr.deployer = '0x1234';
    expect(() => loadManifest(badAddr)).toThrow(ArkManifestError);

    // Invalid policy threshold (minAgreementBps <= 5000)
    const badPolicy = cloneExample();
    ((badPolicy.demo as Record<string, Record<string, unknown>>).policy as Record<string, unknown>).minAgreementBps = 5000;
    expect(() => loadManifest(badPolicy)).toThrow(ArkManifestError);

    // Invalid compiler string
    const badBuild = cloneExample();
    (badBuild.build as Record<string, unknown>).compiler = '0.8.24';
    expect(() => loadManifest(badBuild)).toThrow(ArkManifestError);

    // Invalid git commit
    const badGit = cloneExample();
    (badGit.git as Record<string, unknown>).commit = 'short';
    expect(() => loadManifest(badGit)).toThrow(ArkManifestError);
  });
});
