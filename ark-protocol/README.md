# ARK Protocol v0.1 — Foundry Starter

**Evidence becomes state.**

ARK Protocol is a programmable, evidence-based state protocol for applications that need shared, verifiable state transitions. It is designed as general infrastructure; API health monitoring is the first demo use case, not the protocol's limit.

## Architecture decisions

- Chain: Monad Testnet
- Verification: hybrid (native EIP-712/source quorum + optional allowlisted external verifier)
- Evidence: hybrid (on-chain commitments and metadata; off-chain raw payloads)
- No token in the MVP

## Contracts

- `ArkHub.sol`: protocol module directory
- `ArkRegistry.sol`: schemas, policies, subjects, authorized sources
- `ArkEvidence.sol`: EIP-712 signed evidence commitments
- `ArkStateEngine.sol`: proposal, challenge, resolver decision, finalization

## Prerequisites

- Foundry
- Node.js (for SDK/frontend work)
- Monad Testnet RPC URL
- Testnet MON for deployment transactions

## Setup and validation

```bash
forge build
forge test -vvv
```

The included tests use a minimal local `Vm` interface and do not require `forge-std`.

## Environment

```bash
export MONAD_TESTNET_RPC_URL="https://your-monad-testnet-rpc"
export PRIVATE_KEY="your-deployer-private-key"
```

Never commit private keys or `.env` files.

## EIP-712 signing

The evidence struct is:

```text
Evidence(
  bytes32 subjectId,
  bytes32 sourceId,
  bytes32 evidenceHash,
  bytes32 outcome,
  uint64 observedAt,
  uint64 validUntil,
  uint256 nonce
)
```

The signing domain is:
- name: `ARK Protocol`
- version: `1`
- chainId: current chain
- verifyingContract: deployed `ArkEvidence` address

## Deployment order

1. Deploy `ArkRegistry`.
2. Deploy `ArkEvidence(registry)`.
3. Deploy `ArkStateEngine(registry, evidence)`.
4. Deploy `ArkHub(owner)`.
5. Call `ArkHub.setModules(registry, evidence, stateEngine)`.
6. Register schema and immutable policy.
7. Create a subject and configure authorized source signers.

## Current MVP limitations

1. This is an implementation scaffold, not an audited production protocol.
2. Schema and policy registration are owner-controlled in v0.1.
3. A subject currently uses a single policy ID. Policy updates require a new immutable policy and an explicit subject migration flow.
4. The resolver is a trusted address configured per policy; decentralized arbitration and timeout/fallback are future work.
5. Raw evidence payload availability is off-chain; operators must use durable storage and publish the content hash.
6. The challenge flow records a challenge reason and resolver decision; on-chain counter-evidence aggregation is not implemented yet.
7. Evidence quorum is calculated over the submitted evidence set; all submitted source IDs must be unique.
8. External verifier contracts must be allowlisted operationally and audited independently.
9. Add fuzzing, invariant tests, static analysis, gas benchmarks, and independent security review before mainnet use.

## Next implementation handoff

See [`T3_CODE_DELEGATION.md`](./T3_CODE_DELEGATION.md) for the Opus worker task breakdown, ownership boundaries, dependencies, and acceptance criteria.
