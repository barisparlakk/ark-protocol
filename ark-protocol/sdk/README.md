# @ark-protocol/sdk

Framework-free TypeScript SDK for **ARK Protocol (ABI v1)** built on `viem` 2.x with strict TypeScript, ESM exports, and zero additional runtime dependencies.

Core primitive: **Evidence -> Policy -> State Transition**.

## Installation

From the `ark-protocol` workspace:

```bash
pnpm install
pnpm -r build
```

In a workspace package (`package.json`):

```json
{
  "dependencies": {
    "@ark-protocol/sdk": "workspace:*",
    "viem": "^2.21.0"
  }
}
```

## Quick Start

```ts
import { readFileSync } from 'node:fs';
import { createPublicClient, createWalletClient, http, keccak256, toBytes } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';
import {
  createArkClient,
  decodeArkError,
  isArkErrorName,
  loadManifest,
  signEvidence,
} from '@ark-protocol/sdk';

// 1. Validate and load a deployment manifest (schema: deployments/manifest.schema.json)
const manifest = loadManifest(readFileSync('deployments/31337.json', 'utf8'));

// 2. Create viem clients and the ARK client
const publicClient = createPublicClient({ chain: foundry, transport: http('http://127.0.0.1:8545') });
const walletClient = createWalletClient({
  chain: foundry,
  account: privateKeyToAccount('0x...'), // local Anvil dev key only
  transport: http('http://127.0.0.1:8545'),
});

const ark = createArkClient({
  publicClient,
  walletClient,
  addresses: manifest.addresses,
});

// 3. Sign EIP-712 evidence off-chain and relay it on-chain
const subjectId = manifest.demo!.subjectId;
const sourceId = manifest.demo!.sources['monitor-1']!.sourceId;
const observedAt = BigInt(Math.floor(Date.now() / 1000));

const signed = await ark.signEvidence(monitorAccount, {
  subjectId,
  sourceId,
  evidenceHash: keccak256(toBytes('off-chain-probe-payload')),
  outcome: manifest.demo!.states.OFFLINE!,
  observedAt,
  validUntil: observedAt + 300n,
  nonce: observedAt, // signer-chosen uint64
});

const submitTx = await ark.submitEvidence(signed);
const { events } = await submitTx.wait();

// 4. Propose a state transition and decode custom errors
try {
  const proposeTx = await ark.proposeTransition({
    subjectId,
    toState: manifest.demo!.states.OFFLINE!,
  });
  await proposeTx.wait();
} catch (err) {
  const decoded = decodeArkError(err);
  if (isArkErrorName(decoded, 'InsufficientQuorum')) {
    console.error(decoded.message, decoded.args);
  }
}
```

## API Reference Summary

### Typed ABIs (`@ark-protocol/sdk` & `@ark-protocol/sdk/abi`)
Generated directly from the frozen ABI v1 files in `../abi/*.json` via `pnpm --filter @ark-protocol/sdk gen:abi`:
- `arkRegistryAbi`
- `arkEvidenceAbi`
- `arkStateEngineAbi`
- `arkHubAbi`
- `arkAbis`

### Client (`createArkClient`)
`createArkClient({ publicClient, walletClient?, addresses })`:

- **Registry reads**: `getSchema`, `getSchemaStates`, `isValidState`, `initialState`, `getPolicy`, `getPolicySuccessor`, `getSubject`, `getSource`, `getSubjectSources`, `getSourceOfSigner`, `isAuthorizedSource`, `computeSubjectId`, `getRegistryOwner`, `getRegistryPendingOwner`, `getRegistryBounds`
- **Evidence reads & helpers**: `getEvidence`, `getLatestEvidenceId`, `getLatestEvidence`, `getLatestEvidenceBySubject`, `hashEvidence`, `getDomainSeparator`, `getEip712Domain`, `buildEvidenceTypedData`, `signEvidence`, `computeEvidenceId`
- **StateEngine reads**: `getState`, `getProposal`, `getVerifierGasLimit`
- **Hub reads** (when `addresses.hub` is provided): `getHubModules`, `getHubOwner`, `getHubPendingOwner`
- **Writes** (all return `{ hash, wait(options?) -> Promise<{ receipt, events }> }`):
  - Registry: `registerSchema`, `registerPolicy`, `createSubject` (`registerSubject` alias), `setSubjectActive`, `migrateSubjectPolicy`, `configureSource`, `transferRegistryOwnership`, `acceptRegistryOwnership`
  - Evidence: `submitEvidence`
  - StateEngine: `initializeSubject`, `proposeTransition`, `challenge`, `upholdChallenge`, `dismissChallenge`, `finalize`, `expireProposal`
  - Hub: `setHubModules`, `transferHubOwnership`, `acceptHubOwnership`
- **Timeline & subscriptions**: `getTimeline`, `watchSubject`

### EIP-712 Evidence
- `resolveEip712Domain({ publicClient, evidenceAddress, chainId? })`: reads `eip712Domain()` (EIP-5267) on-chain, falling back to `name = "ARK Protocol"`, `version = "1"`.
- `buildEvidenceTypedData(...)` / `buildEvidenceTypedDataSync(domain, evidence)`: builds typed data and enforces `uint64` bounds on `observedAt`, `validUntil`, and `nonce` client-side (rejecting `> 2^64 - 1`).
- `signEvidence(account, params)`: signs with a viem `LocalAccount` or `WalletClient`, normalizes recovery id `v` to `{27, 28}`, and returns `{ signature, digest, evidenceId, signer, typedData, evidence }`.
- `hashEvidenceTypedData(typedData)` and `computeEvidenceId(...)` / `computeEvidenceIdFromDigest(digest, signer)`: matches on-chain `keccak256(abi.encode(digest, signer))` identically.

### Custom Error Decoding
- `decodeArkError(error)`: decodes all 48 ABI v1 custom errors from raw revert hex, viem errors, or `ArkContractError` into a discriminated union (`ArkDecodedError`) with English `message` and typed `args` (ready for UI localization).
- `isArkErrorName(decoded, name)`, `formatArkError(decoded)`, `ArkContractError`.

### Events, Timeline & Live Watching
- `decodeArkLog(log, options?)` / `decodeArkLogs(logs, options?)`: typed decoders for all 16 ABI v1 events across all four contracts.
- `getTimeline({ subjectId, fromBlock?, toBlock?, includeRegistryEvents? })`: reconstructs a subject's history strictly from logs, ordered by `(blockNumber, logIndex)`.
- `watchSubject({ subjectId, onEvent, onError?, includeRegistryEvents?, pollingInterval? })`: watches live subject events and returns an `unwatch()` function.
- `summarizeTimeline(entries)`: pure reducer that reconstructs subject state, active sources, latest evidence per source, proposals, challenges, and transitions from timeline logs alone.

### Deployment Manifest Validation
- `loadManifest(json)` & `isArkManifest(value)`: hand-written type guards (no `zod` or schema runtime) validating against the repository JSON schema at `../deployments/manifest.schema.json` (`MANIFEST_SCHEMA_PATH`). Returns normalized `addresses` and optional `demo` ids (including precomputed state hashes).

## Timeline Example

```ts
const timeline = await ark.getTimeline({
  subjectId,
  fromBlock: 0n,
});

for (const entry of timeline) {
  switch (entry.kind) {
    case 'evidence_submitted':
      console.log('Evidence', entry.args.evidenceId, entry.args.outcome);
      break;
    case 'transition_proposed':
      console.log('Proposed', entry.args.proposalId, `${entry.args.agreeing}/${entry.args.participants}`);
      break;
    case 'transition_challenged':
      console.log('Challenged', entry.args.proposalId, entry.args.challenger);
      break;
    case 'challenge_resolved':
      console.log('Resolved', entry.args.proposalId, entry.args.challengeUpheld ? 'upheld' : 'dismissed');
      break;
    case 'proposal_expired':
      console.log('Expired', entry.args.proposalId, entry.args.reason);
      break;
    case 'state_transitioned':
      console.log('Finalized', entry.args.newState, 'v' + entry.args.version.toString());
      break;
  }
}
```

## Running the Local Demo & Tests

From `ark-protocol/`:

```bash
# Unit + Anvil integration tests
pnpm -r test

# Unit tests only
pnpm --filter @ark-protocol/sdk test:unit

# End-to-end API health demo against an ephemeral local Anvil
pnpm --filter examples start
```

## Monad Notes

- **Do not assume parallel-execution ordering guarantees.** Monad uses optimistic parallel execution while committing a deterministic linear transaction order within each block. Clients, relayers, and monitor signers must never assume mempool arrival order, cross-transaction wall-clock interleaving, or concurrent submission ordering across independent transactions.
  - Per `(subjectId, sourceId)`, `observedAt` must be strictly increasing (`StaleObservation` otherwise); `nonce` is an unordered signer-chosen `uint64` that only distinguishes payloads.
  - `finalize` re-runs the full aggregation rule over every active source's latest evidence at finalization time; dissenting reports or source rotations landing before finalization are evaluated against the finalized block order.
- **Deployment status:** Nothing is deployed to Monad Testnet yet. Use local Anvil (`chainId: 31337`) for development and testing until a finalized `broadcast` manifest is published under `deployments/`.
