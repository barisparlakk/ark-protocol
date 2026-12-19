import { getAddress, keccak256, toBytes, type Address, type Hex } from 'viem';

import type { FullArkAddresses } from './types.js';

export const MANIFEST_SCHEMA_PATH = 'deployments/manifest.schema.json' as const;

export type ManifestStatus = 'simulated' | 'local-anvil' | 'broadcast';

export interface ManifestTx {
  readonly hash: Hex;
  readonly blockNumber: number;
}

export interface ManifestSimulatedContract {
  readonly address: Address;
  readonly runtimeCodehash: Hex;
}

export interface ManifestFinalizedContract extends ManifestSimulatedContract {
  readonly artifactDeployedBytecodeKeccak256: Hex;
  readonly hasImmutables: boolean;
  readonly deployTx: ManifestTx;
}

export interface ManifestOwners {
  readonly registry: Address;
  readonly hub: Address;
  readonly pendingOwner: Address;
}

export interface ManifestWiring {
  readonly setModulesTx: ManifestTx;
}

export interface ManifestBuild {
  readonly compiler: string;
  readonly optimizer: boolean;
  readonly optimizerRuns: number;
  readonly viaIR: boolean;
  readonly evmVersion: string;
}

export interface ManifestGit {
  readonly commit: string;
  readonly dirty: boolean;
}

export interface ManifestDemoSchema {
  readonly schemaId: Hex;
  readonly name: string;
  readonly initialState: string;
  readonly states: readonly string[];
}

export interface ManifestDemoPolicy {
  readonly policyId: Hex;
  readonly name: string;
  readonly familyId: Hex;
  readonly version: number;
  readonly previousPolicyId: Hex;
  readonly minParticipants: number;
  readonly minAgreeing: number;
  readonly minAgreementBps: number;
  readonly minParticipationBps: number;
  readonly evidenceTTL: number;
  readonly challengePeriod: number;
  readonly resolutionTimeout: number;
  readonly verifier: Address;
  readonly resolver: Address;
}

export interface ManifestDemoSource {
  readonly sourceId: Hex;
  readonly signer: Address;
  readonly active: boolean;
  readonly activeSince: number;
}

export interface ManifestDemoTxs {
  readonly registerSchema: ManifestTx;
  readonly registerPolicy: ManifestTx;
  readonly createSubject: ManifestTx;
  readonly configureSource: readonly ManifestTx[];
}

export interface ManifestDemo {
  readonly subjectId: Hex;
  readonly subjectSalt: Hex;
  readonly subjectSaltPreimage: string;
  readonly creator: Address;
  readonly resolver: Address;
  readonly metadataHash: Hex;
  readonly subjectCreatedAt: number;
  readonly subjectActive: boolean;
  readonly schema: ManifestDemoSchema;
  readonly policy: ManifestDemoPolicy;
  readonly sources: Readonly<Record<string, ManifestDemoSource>>;
  readonly txs: ManifestDemoTxs;
}

export interface SimulatedManifest {
  readonly $schema?: string;
  readonly manifestVersion: 2;
  readonly status: 'simulated';
  readonly chainId: number;
  readonly rpcAlias?: string;
  readonly deployer: Address;
  readonly owners: ManifestOwners;
  readonly contracts: {
    readonly ArkRegistry: ManifestSimulatedContract;
    readonly ArkEvidence: ManifestSimulatedContract;
    readonly ArkStateEngine: ManifestSimulatedContract;
    readonly ArkHub: ManifestSimulatedContract;
  };
  readonly build?: ManifestBuild;
  readonly git?: ManifestGit;
  readonly simulatedAt: number;
}

export interface FinalizedManifest {
  readonly $schema?: string;
  readonly manifestVersion: 2;
  readonly status: 'local-anvil' | 'broadcast';
  readonly chainId: number;
  readonly rpcAlias: string;
  readonly deployer: Address;
  readonly owners: ManifestOwners;
  readonly contracts: {
    readonly ArkRegistry: ManifestFinalizedContract;
    readonly ArkEvidence: ManifestFinalizedContract;
    readonly ArkStateEngine: ManifestFinalizedContract;
    readonly ArkHub: ManifestFinalizedContract;
  };
  readonly wiring: ManifestWiring;
  readonly build: ManifestBuild;
  readonly git: ManifestGit;
  readonly simulatedAt: number;
  readonly timestamp: string;
  readonly demo?: ManifestDemo;
}

export type ArkManifest = SimulatedManifest | FinalizedManifest;

export interface LoadedManifestDemo {
  readonly subjectId: Hex;
  readonly subjectSalt: Hex;
  readonly subjectSaltPreimage: string;
  readonly creator: Address;
  readonly resolver: Address;
  readonly metadataHash: Hex;
  readonly subjectCreatedAt: number;
  readonly subjectActive: boolean;
  readonly schemaId: Hex;
  readonly schemaName: string;
  readonly initialState: string;
  readonly initialStateId: Hex;
  readonly states: Readonly<Record<string, Hex>>;
  readonly policyId: Hex;
  readonly policyName: string;
  readonly familyId: Hex;
  readonly policyVersion: number;
  readonly policy: ManifestDemoPolicy;
  readonly sources: Readonly<Record<string, ManifestDemoSource>>;
  readonly txs: ManifestDemoTxs;
}

export interface LoadedManifest {
  readonly manifest: ArkManifest;
  readonly chainId: number;
  readonly status: ManifestStatus;
  readonly addresses: FullArkAddresses;
  readonly demo?: LoadedManifestDemo;
}

export class ArkManifestError extends Error {
  readonly path: string;

  constructor(path: string, message: string) {
    super(`Invalid manifest at ${path}: ${message}`);
    this.name = 'ArkManifestError';
    this.path = path;
  }
}

const ADDRESS_RE = /^0x[0-9a-fA-F]{40}$/;
const BYTES32_RE = /^0x[0-9a-f]{64}$/;
const COMMIT_RE = /^[0-9a-f]{40}$/;
const SOLC_RE = /^solc [0-9]+\.[0-9]+\.[0-9]+$/;
const ISO_DATETIME_RE =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

const MAX_DURATION_SECONDS = 2_592_000;

type PlainObject = Record<string, unknown>;

function assertPlainObject(value: unknown, path: string): PlainObject {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new ArkManifestError(path, 'expected an object.');
  }
  return value as PlainObject;
}

function assertAllowedKeys(
  obj: PlainObject,
  allowed: readonly string[],
  path: string,
): void {
  const allowedSet = new Set(allowed);
  for (const key of Object.keys(obj)) {
    if (!allowedSet.has(key)) {
      throw new ArkManifestError(`${path}.${key}`, 'unexpected property.');
    }
  }
}

function assertString(value: unknown, path: string): string {
  if (typeof value !== 'string') {
    throw new ArkManifestError(path, 'expected a string.');
  }
  return value;
}

function assertBoolean(value: unknown, path: string): boolean {
  if (typeof value !== 'boolean') {
    throw new ArkManifestError(path, 'expected a boolean.');
  }
  return value;
}

function assertInteger(
  value: unknown,
  path: string,
  bounds?: { readonly min?: number; readonly max?: number },
): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new ArkManifestError(path, 'expected a safe integer.');
  }
  if (bounds?.min !== undefined && value < bounds.min) {
    throw new ArkManifestError(path, `expected integer >= ${bounds.min}, got ${value}.`);
  }
  if (bounds?.max !== undefined && value > bounds.max) {
    throw new ArkManifestError(path, `expected integer <= ${bounds.max}, got ${value}.`);
  }
  return value;
}

function assertAddress(value: unknown, path: string): Address {
  const str = assertString(value, path);
  if (!ADDRESS_RE.test(str)) {
    throw new ArkManifestError(path, 'expected a 0x-prefixed 20-byte address.');
  }
  return getAddress(str);
}

function assertBytes32(value: unknown, path: string): Hex {
  const str = assertString(value, path);
  if (!BYTES32_RE.test(str)) {
    throw new ArkManifestError(path, 'expected a lowercase 0x-prefixed 32-byte hex string.');
  }
  return str as Hex;
}

function assertIsoDateTime(value: unknown, path: string): string {
  const str = assertString(value, path);
  if (!ISO_DATETIME_RE.test(str) || Number.isNaN(Date.parse(str))) {
    throw new ArkManifestError(path, 'expected an ISO 8601 date-time string.');
  }
  return str;
}

function parseTx(value: unknown, path: string): ManifestTx {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(obj, ['hash', 'blockNumber'], path);
  return {
    hash: assertBytes32(obj.hash, `${path}.hash`),
    blockNumber: assertInteger(obj.blockNumber, `${path}.blockNumber`, { min: 0 }),
  };
}

function parseOwners(value: unknown, path: string): ManifestOwners {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(obj, ['registry', 'hub', 'pendingOwner'], path);
  return {
    registry: assertAddress(obj.registry, `${path}.registry`),
    hub: assertAddress(obj.hub, `${path}.hub`),
    pendingOwner: assertAddress(obj.pendingOwner, `${path}.pendingOwner`),
  };
}

function parseWiring(value: unknown, path: string): ManifestWiring {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(obj, ['setModulesTx'], path);
  return {
    setModulesTx: parseTx(obj.setModulesTx, `${path}.setModulesTx`),
  };
}

function parseBuild(value: unknown, path: string): ManifestBuild {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(
    obj,
    ['compiler', 'optimizer', 'optimizerRuns', 'viaIR', 'evmVersion'],
    path,
  );
  const compiler = assertString(obj.compiler, `${path}.compiler`);
  if (!SOLC_RE.test(compiler)) {
    throw new ArkManifestError(
      `${path}.compiler`,
      'expected compiler string matching "solc X.Y.Z".',
    );
  }
  return {
    compiler,
    optimizer: assertBoolean(obj.optimizer, `${path}.optimizer`),
    optimizerRuns: assertInteger(obj.optimizerRuns, `${path}.optimizerRuns`, { min: 0 }),
    viaIR: assertBoolean(obj.viaIR, `${path}.viaIR`),
    evmVersion: assertString(obj.evmVersion, `${path}.evmVersion`),
  };
}

function parseGit(value: unknown, path: string): ManifestGit {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(obj, ['commit', 'dirty'], path);
  const commit = assertString(obj.commit, `${path}.commit`);
  if (!COMMIT_RE.test(commit)) {
    throw new ArkManifestError(
      `${path}.commit`,
      'expected a 40-character lowercase hexadecimal git commit hash.',
    );
  }
  return {
    commit,
    dirty: assertBoolean(obj.dirty, `${path}.dirty`),
  };
}

function parseSimulatedContract(value: unknown, path: string): ManifestSimulatedContract {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(obj, ['address', 'runtimeCodehash'], path);
  return {
    address: assertAddress(obj.address, `${path}.address`),
    runtimeCodehash: assertBytes32(obj.runtimeCodehash, `${path}.runtimeCodehash`),
  };
}

function parseFinalizedContract(value: unknown, path: string): ManifestFinalizedContract {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(
    obj,
    [
      'address',
      'runtimeCodehash',
      'artifactDeployedBytecodeKeccak256',
      'hasImmutables',
      'deployTx',
    ],
    path,
  );
  return {
    address: assertAddress(obj.address, `${path}.address`),
    runtimeCodehash: assertBytes32(obj.runtimeCodehash, `${path}.runtimeCodehash`),
    artifactDeployedBytecodeKeccak256: assertBytes32(
      obj.artifactDeployedBytecodeKeccak256,
      `${path}.artifactDeployedBytecodeKeccak256`,
    ),
    hasImmutables: assertBoolean(obj.hasImmutables, `${path}.hasImmutables`),
    deployTx: parseTx(obj.deployTx, `${path}.deployTx`),
  };
}

function parseDemo(value: unknown, path: string): ManifestDemo {
  const obj = assertPlainObject(value, path);
  assertAllowedKeys(
    obj,
    [
      'subjectId',
      'subjectSalt',
      'subjectSaltPreimage',
      'creator',
      'resolver',
      'metadataHash',
      'subjectCreatedAt',
      'subjectActive',
      'schema',
      'policy',
      'sources',
      'txs',
    ],
    path,
  );

  // schema
  const schemaPath = `${path}.schema`;
  const schemaObj = assertPlainObject(obj.schema, schemaPath);
  assertAllowedKeys(schemaObj, ['schemaId', 'name', 'initialState', 'states'], schemaPath);
  if (!Array.isArray(schemaObj.states) || schemaObj.states.length < 1) {
    throw new ArkManifestError(`${schemaPath}.states`, 'expected a non-empty array of state names.');
  }
  const states = schemaObj.states.map((s, idx) => assertString(s, `${schemaPath}.states[${idx}]`));
  const schema: ManifestDemoSchema = {
    schemaId: assertBytes32(schemaObj.schemaId, `${schemaPath}.schemaId`),
    name: assertString(schemaObj.name, `${schemaPath}.name`),
    initialState: assertString(schemaObj.initialState, `${schemaPath}.initialState`),
    states,
  };

  // policy
  const policyPath = `${path}.policy`;
  const policyObj = assertPlainObject(obj.policy, policyPath);
  assertAllowedKeys(
    policyObj,
    [
      'policyId',
      'name',
      'familyId',
      'version',
      'previousPolicyId',
      'minParticipants',
      'minAgreeing',
      'minAgreementBps',
      'minParticipationBps',
      'evidenceTTL',
      'challengePeriod',
      'resolutionTimeout',
      'verifier',
      'resolver',
    ],
    policyPath,
  );
  const policy: ManifestDemoPolicy = {
    policyId: assertBytes32(policyObj.policyId, `${policyPath}.policyId`),
    name: assertString(policyObj.name, `${policyPath}.name`),
    familyId: assertBytes32(policyObj.familyId, `${policyPath}.familyId`),
    version: assertInteger(policyObj.version, `${policyPath}.version`, { min: 1 }),
    previousPolicyId: assertBytes32(policyObj.previousPolicyId, `${policyPath}.previousPolicyId`),
    minParticipants: assertInteger(policyObj.minParticipants, `${policyPath}.minParticipants`, {
      min: 1,
      max: 16,
    }),
    minAgreeing: assertInteger(policyObj.minAgreeing, `${policyPath}.minAgreeing`, {
      min: 1,
      max: 16,
    }),
    minAgreementBps: assertInteger(policyObj.minAgreementBps, `${policyPath}.minAgreementBps`, {
      min: 5001,
      max: 10000,
    }),
    minParticipationBps: assertInteger(
      policyObj.minParticipationBps,
      `${policyPath}.minParticipationBps`,
      { min: 0, max: 10000 },
    ),
    evidenceTTL: assertInteger(policyObj.evidenceTTL, `${policyPath}.evidenceTTL`, {
      min: 60,
      max: MAX_DURATION_SECONDS,
    }),
    challengePeriod: assertInteger(policyObj.challengePeriod, `${policyPath}.challengePeriod`, {
      min: 60,
      max: MAX_DURATION_SECONDS,
    }),
    resolutionTimeout: assertInteger(
      policyObj.resolutionTimeout,
      `${policyPath}.resolutionTimeout`,
      { min: 1, max: MAX_DURATION_SECONDS },
    ),
    verifier: assertAddress(policyObj.verifier, `${policyPath}.verifier`),
    resolver: assertAddress(policyObj.resolver, `${policyPath}.resolver`),
  };

  // sources
  const sourcesPath = `${path}.sources`;
  const sourcesObj = assertPlainObject(obj.sources, sourcesPath);
  const sourceKeys = Object.keys(sourcesObj);
  if (sourceKeys.length < 1 || sourceKeys.length > 16) {
    throw new ArkManifestError(
      sourcesPath,
      `expected between 1 and 16 sources, got ${sourceKeys.length}.`,
    );
  }
  const sources: Record<string, ManifestDemoSource> = {};
  for (const key of sourceKeys) {
    const entryPath = `${sourcesPath}.${key}`;
    const entryObj = assertPlainObject(sourcesObj[key], entryPath);
    assertAllowedKeys(entryObj, ['sourceId', 'signer', 'active', 'activeSince'], entryPath);
    sources[key] = {
      sourceId: assertBytes32(entryObj.sourceId, `${entryPath}.sourceId`),
      signer: assertAddress(entryObj.signer, `${entryPath}.signer`),
      active: assertBoolean(entryObj.active, `${entryPath}.active`),
      activeSince: assertInteger(entryObj.activeSince, `${entryPath}.activeSince`, { min: 0 }),
    };
  }

  // txs
  const txsPath = `${path}.txs`;
  const txsObj = assertPlainObject(obj.txs, txsPath);
  assertAllowedKeys(
    txsObj,
    ['registerSchema', 'registerPolicy', 'createSubject', 'configureSource'],
    txsPath,
  );
  if (!Array.isArray(txsObj.configureSource)) {
    throw new ArkManifestError(`${txsPath}.configureSource`, 'expected an array of transactions.');
  }
  const configureSource = txsObj.configureSource.map((tx, idx) =>
    parseTx(tx, `${txsPath}.configureSource[${idx}]`),
  );

  return {
    subjectId: assertBytes32(obj.subjectId, `${path}.subjectId`),
    subjectSalt: assertBytes32(obj.subjectSalt, `${path}.subjectSalt`),
    subjectSaltPreimage: assertString(obj.subjectSaltPreimage, `${path}.subjectSaltPreimage`),
    creator: assertAddress(obj.creator, `${path}.creator`),
    resolver: assertAddress(obj.resolver, `${path}.resolver`),
    metadataHash: assertBytes32(obj.metadataHash, `${path}.metadataHash`),
    subjectCreatedAt: assertInteger(obj.subjectCreatedAt, `${path}.subjectCreatedAt`, { min: 0 }),
    subjectActive: assertBoolean(obj.subjectActive, `${path}.subjectActive`),
    schema,
    policy,
    sources,
    txs: {
      registerSchema: parseTx(txsObj.registerSchema, `${txsPath}.registerSchema`),
      registerPolicy: parseTx(txsObj.registerPolicy, `${txsPath}.registerPolicy`),
      createSubject: parseTx(txsObj.createSubject, `${txsPath}.createSubject`),
      configureSource,
    },
  };
}

function parseManifestObject(value: unknown): ArkManifest {
  const root = assertPlainObject(value, '$');
  assertAllowedKeys(
    root,
    [
      '$schema',
      'manifestVersion',
      'status',
      'chainId',
      'rpcAlias',
      'deployer',
      'owners',
      'contracts',
      'wiring',
      'build',
      'git',
      'simulatedAt',
      'timestamp',
      'demo',
    ],
    '$',
  );

  const $schema =
    root.$schema !== undefined ? assertString(root.$schema, '$.$schema') : undefined;

  if (root.manifestVersion !== 2) {
    throw new ArkManifestError('$.manifestVersion', 'expected manifestVersion === 2.');
  }

  const statusRaw = assertString(root.status, '$.status');
  if (
    statusRaw !== 'simulated' &&
    statusRaw !== 'local-anvil' &&
    statusRaw !== 'broadcast'
  ) {
    throw new ArkManifestError(
      '$.status',
      'expected status to be "simulated", "local-anvil", or "broadcast".',
    );
  }
  const status: ManifestStatus = statusRaw;

  const chainId = assertInteger(root.chainId, '$.chainId', { min: 1 });
  const deployer = assertAddress(root.deployer, '$.deployer');
  const owners = parseOwners(root.owners, '$.owners');
  const simulatedAt = assertInteger(root.simulatedAt, '$.simulatedAt');

  const contractsObj = assertPlainObject(root.contracts, '$.contracts');
  assertAllowedKeys(
    contractsObj,
    ['ArkRegistry', 'ArkEvidence', 'ArkStateEngine', 'ArkHub'],
    '$.contracts',
  );

  if (status === 'simulated') {
    if (root.wiring !== undefined) {
      throw new ArkManifestError('$.wiring', 'simulated manifests must not contain wiring.');
    }
    if (root.timestamp !== undefined) {
      throw new ArkManifestError('$.timestamp', 'simulated manifests must not contain timestamp.');
    }
    if (root.demo !== undefined) {
      throw new ArkManifestError('$.demo', 'simulated manifests must not contain demo.');
    }

    const rpcAlias =
      root.rpcAlias !== undefined ? assertString(root.rpcAlias, '$.rpcAlias') : undefined;
    const build = root.build !== undefined ? parseBuild(root.build, '$.build') : undefined;
    const git = root.git !== undefined ? parseGit(root.git, '$.git') : undefined;

    return {
      ...($schema !== undefined ? { $schema } : {}),
      manifestVersion: 2,
      status: 'simulated',
      chainId,
      ...(rpcAlias !== undefined ? { rpcAlias } : {}),
      deployer,
      owners,
      contracts: {
        ArkRegistry: parseSimulatedContract(contractsObj.ArkRegistry, '$.contracts.ArkRegistry'),
        ArkEvidence: parseSimulatedContract(contractsObj.ArkEvidence, '$.contracts.ArkEvidence'),
        ArkStateEngine: parseSimulatedContract(
          contractsObj.ArkStateEngine,
          '$.contracts.ArkStateEngine',
        ),
        ArkHub: parseSimulatedContract(contractsObj.ArkHub, '$.contracts.ArkHub'),
      },
      ...(build !== undefined ? { build } : {}),
      ...(git !== undefined ? { git } : {}),
      simulatedAt,
    };
  }

  if (status === 'local-anvil' && chainId !== 31337) {
    throw new ArkManifestError('$.chainId', 'local-anvil manifests must have chainId 31337.');
  }
  if (status === 'broadcast' && chainId === 31337) {
    throw new ArkManifestError('$.chainId', 'broadcast manifests must not have chainId 31337.');
  }

  const rpcAlias = assertString(root.rpcAlias, '$.rpcAlias');
  const wiring = parseWiring(root.wiring, '$.wiring');
  const build = parseBuild(root.build, '$.build');
  const git = parseGit(root.git, '$.git');
  const timestamp = assertIsoDateTime(root.timestamp, '$.timestamp');
  const demo = root.demo !== undefined ? parseDemo(root.demo, '$.demo') : undefined;

  return {
    ...($schema !== undefined ? { $schema } : {}),
    manifestVersion: 2,
    status,
    chainId,
    rpcAlias,
    deployer,
    owners,
    contracts: {
      ArkRegistry: parseFinalizedContract(contractsObj.ArkRegistry, '$.contracts.ArkRegistry'),
      ArkEvidence: parseFinalizedContract(contractsObj.ArkEvidence, '$.contracts.ArkEvidence'),
      ArkStateEngine: parseFinalizedContract(
        contractsObj.ArkStateEngine,
        '$.contracts.ArkStateEngine',
      ),
      ArkHub: parseFinalizedContract(contractsObj.ArkHub, '$.contracts.ArkHub'),
    },
    wiring,
    build,
    git,
    simulatedAt,
    timestamp,
    ...(demo !== undefined ? { demo } : {}),
  };
}

/**
 * Type guard validating whether an unknown value conforms to `deployments/manifest.schema.json`.
 */
export function isArkManifest(value: unknown): value is ArkManifest {
  try {
    parseManifestObject(value);
    return true;
  } catch {
    return false;
  }
}

function buildLoadedDemo(demo: ManifestDemo): LoadedManifestDemo {
  const states: Record<string, Hex> = {};
  for (const stateName of demo.schema.states) {
    states[stateName] = keccak256(toBytes(stateName));
  }
  const initialStateId =
    states[demo.schema.initialState] ?? keccak256(toBytes(demo.schema.initialState));

  return {
    subjectId: demo.subjectId,
    subjectSalt: demo.subjectSalt,
    subjectSaltPreimage: demo.subjectSaltPreimage,
    creator: demo.creator,
    resolver: demo.resolver,
    metadataHash: demo.metadataHash,
    subjectCreatedAt: demo.subjectCreatedAt,
    subjectActive: demo.subjectActive,
    schemaId: demo.schema.schemaId,
    schemaName: demo.schema.name,
    initialState: demo.schema.initialState,
    initialStateId,
    states,
    policyId: demo.policy.policyId,
    policyName: demo.policy.name,
    familyId: demo.policy.familyId,
    policyVersion: demo.policy.version,
    policy: demo.policy,
    sources: demo.sources,
    txs: demo.txs,
  };
}

/**
 * Validates an ARK Protocol deployment manifest (JSON string or parsed object) against
 * `deployments/manifest.schema.json` using hand-written guards and returns normalized
 * contract addresses and optional demo identifiers.
 */
export function loadManifest(json: unknown): LoadedManifest {
  let parsed: unknown = json;
  if (typeof json === 'string') {
    try {
      parsed = JSON.parse(json) as unknown;
    } catch (err) {
      throw new ArkManifestError(
        '$',
        `failed to parse JSON: ${err instanceof Error ? err.message : String(err)}`,
      );
    }
  }

  const manifest = parseManifestObject(parsed);
  const addresses: FullArkAddresses = {
    registry: manifest.contracts.ArkRegistry.address,
    evidence: manifest.contracts.ArkEvidence.address,
    stateEngine: manifest.contracts.ArkStateEngine.address,
    hub: manifest.contracts.ArkHub.address,
  };

  const demo =
    manifest.status !== 'simulated' && manifest.demo !== undefined
      ? buildLoadedDemo(manifest.demo)
      : undefined;

  return {
    manifest,
    chainId: manifest.chainId,
    status: manifest.status,
    addresses,
    ...(demo !== undefined ? { demo } : {}),
  };
}
