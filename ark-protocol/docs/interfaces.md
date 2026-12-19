# ARK Protocol — External Interfaces (ABI v1 candidate)

> **Status: ABI v1 candidate.** This is the surface the SDK, indexer and frontend build on. The
> Solidity interfaces in `src/interfaces/` are the source of truth; every contract inherits its
> interface, so the compiled ABI cannot drift from them. Selectors are listed in the appendix.

Core primitive: **Evidence → Policy → State Transition**. Evidence is signed off-chain by authorized
sources (EIP-712), committed on-chain (hash + metadata), aggregated by the subject's policy, and a
state transition becomes final only after a challenge window.

## Modules

| Contract | Interface | Role |
|---|---|---|
| ArkHub | `IArkHub` | Directory of module addresses. No protocol privileges. |
| ArkRegistry | `IArkRegistry` | Schemas, versioned policies, subjects, sources. |
| ArkEvidence | `IArkEvidence` | EIP-712 evidence verification and storage. |
| ArkStateEngine | `IArkStateEngine` | Proposals, challenges, finalization, state reads. |
| (external) | `IArkVerifier` | Optional per-policy verifier, called via bounded `staticcall`. |

Deployment order: `ArkRegistry(owner)` → `ArkEvidence(registry)` → `ArkStateEngine(registry, evidence)`
(the engine checks `evidence.registry() == registry`) → `ArkHub(owner).setModules(...)`.

## Roles and trust assumptions

| Role | Powers | Trust |
|---|---|---|
| Registry owner | Register schemas and policies. Two-step ownership. | Curates the policy catalogue. No power over existing subjects, evidence or proposals. |
| Subject creator | Configure sources, (de)activate the subject, migrate the subject to a newer policy version, challenge. | Fully trusted for its own subject: it chooses who may attest. |
| Source signer | Sign evidence for its source; challenge proposals of its subject while active. | One signer can back at most one active source per subject. |
| Policy resolver | Resolve challenges (uphold → Rejected, dismiss → finalizable). Challenge. | Trusted arbiter. Liveness: if it does not act within `resolutionTimeout`, the challenged proposal expires (fails closed). |
| Anyone | Relay evidence, propose, finalize, expire. | Permissionless; cannot choose which evidence counts. |
| Hub owner | Update module addresses in the directory. | Deployer must give hub and registry the same owner (they are separate admins). |

There is no token, no bond and no on-chain arbitration. Challenge spam is bounded by restricting
challengers to subject stakeholders and allowing one challenge per proposal.

## Aggregation rule (normative)

On `proposeTransition(subjectId, toState)` the engine iterates the subject's sources (registration
order, at most `MAX_SOURCES_PER_SUBJECT = 16`) and, for each **active** source, reads that source's
**latest** evidence. The evidence is **counted** iff all of:

1. it was signed by the source's current signer;
2. `observedAt > state.lastTransitionAt` (strictly after the last finalized transition);
3. `observedAt > source.activeSince` (strictly after the source's last configuration change);
4. `validUntil >= block.timestamp`;
5. `validUntil - observedAt <= policy.evidenceTTL` for the subject's **current** policy;
6. its signer has not already been counted (defensive; the registry already enforces this).

`participants` = counted evidence; `agreeing` = counted evidence with `outcome == toState`.
The proposal is accepted iff `participants >= minParticipants`, `agreeing >= minAgreeing` and
`agreeing * 10_000 >= participants * minAgreementBps`. Policies require `minAgreementBps > 5000`, so at
most one target state can satisfy the rule for a given evidence snapshot.

Example (API health, 3 monitors, policy 2 / 2 / 6000): 2 OFFLINE + 1 HEALTHY → `OFFLINE` passes
(2 agreeing, 6666 bps), `HEALTHY` fails with `InsufficientQuorum(1, 2)`.

The committed evidence set is every counted evidence id (agreeing and dissenting), in source order.
`evidenceRoot = keccak256(abi.encode(evidenceIds))`; the ids are emitted in `TransitionProposed`.

## Proposal lifecycle (normative)

```
            challenge (once, now < challengeDeadline, stakeholder only)
  Pending ───────────────────────────────────────────────▶ Challenged
     │  ▲                                                     │
     │  └──── resolveChallenge(false), now <= resolveBy ──────┤  (challengeDeadline = now,
     │                                                         │   expiresAt = now + evidenceTTL)
     │        resolveChallenge(true),  now <= resolveBy ──────▶ Rejected
     │        expireProposal,          now >  resolveBy ──────▶ Expired(ResolverTimeout)
     │
     ├── finalize, challengeDeadline <= now <= expiresAt ─────▶ Finalized
     ├── expireProposal, now > expiresAt ─────────────────────▶ Expired(FinalizationWindowElapsed)
     └── expireProposal, version or policy moved (also from Challenged) ─▶ Expired(Superseded)
```

- `challengeDeadline = proposedAt + challengePeriod`; `expiresAt = challengeDeadline + evidenceTTL`;
  `resolveBy = challengedAt + resolutionTimeout`.
- `finalize` also requires the subject to be active and the proposal not superseded
  (`subjectVersion`, `fromState` and `policyId` still current); otherwise it reverts and the proposal
  can be expired.
- Several proposals may be pending for one subject. The first to finalize bumps `version`; the rest
  can never finalize (`StaleProposal`) and can be expired as `Superseded`.
- `proposalId = keccak256(abi.encode(chainid, engine, subjectId, policyId, subjectVersion, fromState, toState, evidenceRoot))`.
  Re-proposing the same evidence set reverts `ProposalAlreadyExists` (also after a rejection).

## EIP-712

Domain: `name = "ARK Protocol"`, `version = "1"`, `chainId = block.chainid`, `verifyingContract = ArkEvidence`.
The separator is cached and recomputed if `block.chainid` changes. `eip712Domain()` (EIP-5267) is exposed.

```
Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)
```

Signatures: exactly 65 bytes `r ‖ s ‖ v`, `v ∈ {27, 28}`, low-s (`s <= n/2`), non-zero recovery.
EIP-2098 64-byte signatures and `v ∈ {0, 1}` are rejected. Nonces are strictly sequential per signer
(across all subjects): the signed `nonce` must equal `nonces(signer)`.

`evidenceId = keccak256(abi.encode(digest, signer))`.

---

## IArkRegistry

### Structs

| Struct | Fields | Notes |
|---|---|---|
| `Schema` | `bytes32 initialState, uint8 stateCount, bool exists` | Immutable. State list via `getSchemaStates`. |
| `PolicyConfig` | `bytes32 schemaId, bytes32 previousPolicyId, uint16 minParticipants, uint16 minAgreeing, uint16 minAgreementBps, uint32 evidenceTTL, uint32 challengePeriod, uint32 resolutionTimeout, address verifier, address resolver` | Input to `registerPolicy`. |
| `Policy` | `bytes32 schemaId, bytes32 familyId, bytes32 previousPolicyId, uint32 version, uint16 minParticipants, uint16 minAgreeing, uint16 minAgreementBps, uint32 evidenceTTL, uint32 challengePeriod, uint32 resolutionTimeout, address verifier, address resolver, bool exists` | Immutable. `familyId` = id of version 1 of the lineage. |
| `Subject` | `address creator, uint64 createdAt, uint8 sourceCount, bool active, bool exists, bytes32 schemaId, bytes32 policyId, bytes32 metadataHash` | `policyId` changes only through migration. |
| `Source` | `address signer, uint64 activeSince, bool active, bool exists` | `activeSince` = time of last `configureSource`. |
| `SourceInfo` | `bytes32 sourceId, address signer, uint64 activeSince, bool active` | Row of `getSubjectSources`. |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `MAX_STATES_PER_SCHEMA() → uint256` | view | 32. |
| `MAX_SOURCES_PER_SUBJECT() → uint256` | view | 16. Total sourceIds ever configured per subject. |
| `MAX_DURATION() → uint256` | view | 30 days; cap for TTL, challenge period, resolution timeout. |
| `owner() / pendingOwner() → address` | view | |
| `transferOwnership(address newOwner)` | owner | Starts two-step transfer; `address(0)` cancels. |
| `acceptOwnership()` | pending owner | Completes transfer. |
| `registerSchema(bytes32 schemaId, bytes32[] stateIds, bytes32 initialState)` | owner | 1–32 unique non-zero states; `initialState` must be one of them. |
| `registerPolicy(bytes32 policyId, PolicyConfig config)` | owner | Validates `1 <= minAgreeing <= minParticipants <= 16`, `5000 < bps <= 10000`, durations in `[1, 30 days]`, resolver non-zero, verifier zero or a contract. Non-zero `previousPolicyId` → same schema, no existing successor, `version = prev + 1`. |
| `createSubject(bytes32 salt, bytes32 policyId, bytes32 metadataHash) → bytes32 subjectId` | anyone | `subjectId = computeSubjectId(msg.sender, salt)`; schema taken from policy; starts active. |
| `setSubjectActive(bytes32 subjectId, bool active)` | creator | Inactive subjects accept no evidence, proposals or finalization. |
| `migrateSubjectPolicy(bytes32 subjectId, bytes32 newPolicyId)` | creator | Same family, strictly higher version. Supersedes proposals made under the previous policy. |
| `configureSource(bytes32 subjectId, bytes32 sourceId, address signer, bool active)` | creator | Add / rotate / deactivate / reactivate. Resets `activeSince`. Active signer must be unbound in this subject. |
| `computeSubjectId(address creator, bytes32 salt) → bytes32` | view | `keccak256(abi.encode(chainid, registry, creator, salt))`. |
| `getSchema(bytes32) → Schema` | view | Zeroed struct if unknown. |
| `getSchemaStates(bytes32) → bytes32[]` | view | Registration order. |
| `isValidState(bytes32 schemaId, bytes32 stateId) → bool` | view | |
| `initialState(bytes32 schemaId) → bytes32` | view | Reverts `SchemaNotFound`. |
| `getPolicy(bytes32) → Policy` | view | Zeroed struct if unknown. |
| `policySuccessor(bytes32 policyId) → bytes32` | view | Next version id or 0. |
| `getSubject(bytes32) → Subject` | view | Zeroed struct if unknown. |
| `getSource(bytes32 subjectId, bytes32 sourceId) → Source` | view | |
| `getSubjectSources(bytes32 subjectId) → SourceInfo[]` | view | All sources ever configured (≤ 16), registration order. |
| `sourceOfSigner(bytes32 subjectId, address signer) → bytes32` | view | Active binding only; 0 if none. |
| `isAuthorizedSource(bytes32 subjectId, bytes32 sourceId, address signer) → bool` | view | Active and current signer. |

### Events

| Event | Indexed | Notes |
|---|---|---|
| `OwnershipTransferStarted(address previousOwner, address newOwner)` | both | |
| `OwnershipTransferred(address previousOwner, address newOwner)` | both | Also emitted by the constructor. |
| `SchemaRegistered(bytes32 schemaId, bytes32 initialState, bytes32[] stateIds)` | schemaId, initialState | Full state list. |
| `PolicyRegistered(bytes32 policyId, bytes32 familyId, bytes32 schemaId, bytes32 previousPolicyId, uint32 version, Policy policy)` | policyId, familyId, schemaId | Full stored policy. |
| `SubjectCreated(bytes32 subjectId, address creator, bytes32 policyId, bytes32 schemaId, bytes32 salt, bytes32 metadataHash)` | subjectId, creator, policyId | |
| `SubjectActiveSet(bytes32 subjectId, bool active)` | subjectId | |
| `SubjectPolicyMigrated(bytes32 subjectId, bytes32 fromPolicyId, bytes32 toPolicyId)` | all three | |
| `SourceConfigured(bytes32 subjectId, bytes32 sourceId, address signer, address previousSigner, bool active, uint64 activeSince)` | subjectId, sourceId, signer | `previousSigner = 0` on first add. |

### Errors

`Unauthorized(address caller)`, `ZeroAddress()`, `InvalidSchema()`, `SchemaAlreadyExists(bytes32)`,
`SchemaNotFound(bytes32)`, `InvalidPolicy()`, `PolicyAlreadyExists(bytes32)`, `PolicyNotFound(bytes32)`,
`PolicyHasSuccessor(bytes32 policyId, bytes32 successorId)`, `SubjectAlreadyExists(bytes32)`,
`SubjectNotFound(bytes32)`, `InvalidMigration(bytes32 fromPolicyId, bytes32 toPolicyId)`, `InvalidSource()`,
`TooManySources(uint256 max)`, `SignerAlreadyBound(address signer, bytes32 sourceId)`.

## IArkEvidence

### Structs

| Struct | Fields | Notes |
|---|---|---|
| `EvidenceRecord` | `bytes32 subjectId, bytes32 sourceId, bytes32 evidenceHash, bytes32 outcome, address signer, uint64 observedAt, bool exists, uint64 validUntil, uint64 nonce` | Field order follows storage packing. `nonce` stored as uint64 (signed as uint256). |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `EVIDENCE_TYPEHASH() → bytes32` | view | See EIP-712 section. |
| `registry() → IArkRegistry` | view | |
| `nonces(address signer) → uint256` | view | Next expected nonce. |
| `domainSeparator() → bytes32` | view | Cached; recomputed on chain-id change. |
| `eip712Domain() → (bytes1, string, string, uint256, address, bytes32, uint256[])` | view | EIP-5267; fields `0x0f`. |
| `hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce) → bytes32` | view | EIP-712 digest to sign. |
| `submitEvidence(bytes32 subjectId, bytes32 sourceId, bytes32 evidenceHash, bytes32 outcome, uint64 observedAt, uint64 validUntil, uint256 nonce, bytes signature) → bytes32 evidenceId` | anyone (relay) | Checks in order: subject active; `evidenceHash != 0`; `outcome` is a schema state; `createdAt <= observedAt <= now <= validUntil`; `validUntil - observedAt <= policy TTL`; `observedAt` strictly newer than the source's latest; signature; signer authorized for `sourceId`; nonce. Sets the source's latest pointer. |
| `getEvidence(bytes32 evidenceId) → EvidenceRecord` | view | Zeroed if unknown. |
| `latestEvidenceId(bytes32 subjectId, bytes32 sourceId) → bytes32` | view | |
| `getLatestEvidence(bytes32 subjectId, bytes32 sourceId) → (bytes32 evidenceId, EvidenceRecord record)` | view | Used by the engine. |

### Events

| Event | Indexed |
|---|---|
| `EvidenceSubmitted(bytes32 evidenceId, bytes32 subjectId, bytes32 sourceId, address signer, bytes32 outcome, bytes32 evidenceHash, uint64 observedAt, uint64 validUntil, uint256 nonce)` | evidenceId, subjectId, sourceId |

### Errors

`InvalidRegistry()`, `SubjectNotActive(bytes32 subjectId)`, `InvalidEvidenceHash()`, `InvalidOutcome(bytes32 outcome)`,
`InvalidObservationWindow(uint64 observedAt, uint64 validUntil)`, `EvidenceTTLExceeded(uint256 span, uint256 maxTTL)`,
`StaleObservation(uint64 observedAt, uint64 latestObservedAt)`, `InvalidSignatureLength(uint256 length)`,
`InvalidSignatureS()`, `InvalidSignatureV(uint8 v)`, `InvalidSigner()`, `UnauthorizedSource(bytes32 sourceId, address signer)`,
`InvalidNonce(address signer, uint256 expected, uint256 provided)`, `DuplicateEvidence(bytes32 evidenceId)` (unreachable guard).

## IArkStateEngine

### Types

| Type | Values / fields |
|---|---|
| `enum ProposalStatus` | `None(0), Pending(1), Challenged(2), Finalized(3), Rejected(4), Expired(5)` |
| `enum ExpiryReason` | `None(0), Superseded(1), FinalizationWindowElapsed(2), ResolverTimeout(3)` |
| `struct StateRecord` | `bytes32 currentState, uint64 version, uint64 lastTransitionAt, bool initialized, bytes32 lastTransitionId` |
| `struct Proposal` | `bytes32 subjectId, bytes32 policyId, bytes32 fromState, bytes32 toState, bytes32 evidenceRoot, uint64 subjectVersion, uint64 proposedAt, uint64 challengeDeadline, uint64 expiresAt, address proposer, uint64 challengedAt, ProposalStatus status, uint8 participants, uint8 agreeing` |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `VERIFIER_GAS_LIMIT() → uint256` | view | 150 000 gas forwarded to the verifier. |
| `registry() → IArkRegistry`, `evidence() → IArkEvidence` | view | |
| `initializeSubject(bytes32 subjectId)` | anyone | Idempotent; emits `StateInitialized` once. Done implicitly by the first proposal. |
| `proposeTransition(bytes32 subjectId, bytes32 toState) → bytes32 proposalId` | anyone | Applies the aggregation rule, then the optional verifier. |
| `challenge(bytes32 proposalId, bytes32 reasonHash)` | creator, resolver, active source signer | Once per proposal, `now < challengeDeadline`, `reasonHash != 0`. |
| `resolveChallenge(bytes32 proposalId, bool challengeUpheld)` | policy resolver | `true` → Rejected; `false` → Pending, finalizable immediately. Only while `now <= resolveBy`. Uses the resolver of the proposal's policy. |
| `finalize(bytes32 proposalId)` | anyone | `challengeDeadline <= now <= expiresAt`, subject active, not superseded. Bumps `version`. |
| `expireProposal(bytes32 proposalId)` | anyone | Pending/Challenged → Expired with the first matching reason: Superseded, FinalizationWindowElapsed, ResolverTimeout. Reverts `ProposalNotExpirable` otherwise. |
| `getState(bytes32 subjectId) → StateRecord` | view | Uninitialized subject: initial state, version 0, `initialized = false`. Unknown subject: `SubjectNotFound`. **Only finalized state is ever returned.** |
| `getProposal(bytes32 proposalId) → Proposal` | view | Zeroed (`status = None`) if unknown. |

### Events

| Event | Indexed | Notes |
|---|---|---|
| `StateInitialized(bytes32 subjectId, bytes32 initialState)` | subjectId | |
| `TransitionProposed(bytes32 proposalId, bytes32 subjectId, address proposer, bytes32 policyId, uint64 subjectVersion, bytes32 fromState, bytes32 toState, bytes32 evidenceRoot, bytes32[] evidenceIds, uint8 agreeing, uint8 participants, uint64 challengeDeadline, uint64 expiresAt)` | proposalId, subjectId, proposer | Full committed evidence set. |
| `TransitionChallenged(bytes32 proposalId, bytes32 subjectId, address challenger, bytes32 reasonHash, uint64 resolveBy)` | proposalId, subjectId, challenger | |
| `ChallengeResolved(bytes32 proposalId, bytes32 subjectId, address resolver, bool challengeUpheld, uint64 challengeDeadline, uint64 expiresAt)` | proposalId, subjectId, resolver | `challengeUpheld = true` is the rejection event. Deadlines are the post-resolution values. |
| `ProposalExpired(bytes32 proposalId, bytes32 subjectId, ExpiryReason reason)` | proposalId, subjectId | |
| `StateTransitioned(bytes32 subjectId, bytes32 proposalId, address finalizer, bytes32 previousState, bytes32 newState, uint64 version)` | subjectId, proposalId, finalizer | |

### Errors

`InvalidModule()`, `SubjectNotFound(bytes32)`, `SubjectNotActive(bytes32)`, `InvalidTargetState(bytes32 toState)`,
`InsufficientParticipation(uint256 participants, uint256 required)`, `InsufficientQuorum(uint256 agreeing, uint256 required)`,
`InsufficientAgreement(uint256 agreeing, uint256 participants, uint256 requiredBps)`, `ProposalAlreadyExists(bytes32)`,
`InsufficientGasForVerifier(uint256 available, uint256 required)`, `VerifierRejected(address verifier)`,
`InvalidProposalStatus(bytes32 proposalId, ProposalStatus status)`, `InvalidReasonHash()`, `UnauthorizedChallenger(address)`,
`AlreadyChallenged(bytes32)`, `ChallengeWindowClosed(uint64 challengeDeadline)`, `UnauthorizedResolver(address)`,
`ResolutionWindowClosed(uint64 resolveBy)`, `ChallengeWindowActive(uint64 challengeDeadline)`,
`FinalizationWindowElapsed(uint64 expiresAt)`, `StaleProposal(bytes32)`, `ProposalNotExpirable(bytes32)`.

## IArkVerifier

`verify(bytes32 proposalId, bytes32 subjectId, bytes32 fromState, bytes32 toState, bytes32[] evidenceIds) view → bool`

Called with exactly `VERIFIER_GAS_LIMIT` gas via `staticcall`. The engine first checks the verifier
has code (which also warms the account, so cold-access pricing does not eat into the budget), then requires
`gasleft() >= 150_000 * 64 / 63 + 10_000` (else `InsufficientGasForVerifier`), so a caller cannot
starve the verifier. Only 32 bytes of returndata are copied. The proposal is accepted only if the call
succeeds, `returndatasize == 32` and the word equals `1`; any revert, out-of-gas, empty, longer or
non-bool return yields `VerifierRejected(verifier)`.

## IArkHub

| Member | Notes |
|---|---|
| `PROTOCOL_VERSION() → uint256` | 1 |
| `owner()`, `pendingOwner()`, `registry()`, `evidence()`, `stateEngine()` → address | |
| `setModules(address registry, address evidence, address stateEngine)` | owner; non-zero |
| `transferOwnership(address)` / `acceptOwnership()` | two-step; `address(0)` cancels |
| `ModuleUpdated(bytes32 indexed module, address indexed previous, address indexed current)` | module ∈ `"REGISTRY"`, `"EVIDENCE"`, `"STATE_ENGINE"` (bytes32 right-padded) |
| `OwnershipTransferStarted`, `OwnershipTransferred` | as registry |
| `Unauthorized(address caller)`, `ZeroAddress()` | |

## Bounds

| Bound | Value | Where |
|---|---|---|
| States per schema | 32 | `registerSchema` loop |
| Sources per subject | 16 | `configureSource`, `getSubjectSources`, `proposeTransition` loop (+ 16×16 signer dedupe) |
| Durations | ≤ 30 days | TTL, challenge period, resolution timeout |
| Verifier gas | 150 000 | `proposeTransition` |
| Worst-case `proposeTransition` (16 sources, isolated tx) | ≈ 703k gas | `test_proposeTransition_maxSourcesGas` with `--isolate` |

## Appendix: selectors and topics

Produced by `forge inspect <Interface> methodIdentifiers|events|errors`. Events list the full 32-byte topic0.


### IArkRegistry

| Kind | Selector | Signature |
|---|---|---|
| function | `0xb1724b46` | `MAX_DURATION()` |
| function | `0x8a0aba36` | `MAX_SOURCES_PER_SUBJECT()` |
| function | `0x82adbca9` | `MAX_STATES_PER_SCHEMA()` |
| function | `0x79ba5097` | `acceptOwnership()` |
| function | `0xc52e748e` | `computeSubjectId(address,bytes32)` |
| function | `0xe3d8ec91` | `configureSource(bytes32,bytes32,address,bool)` |
| function | `0x59d68abe` | `createSubject(bytes32,bytes32,bytes32)` |
| function | `0xa3f685f9` | `getPolicy(bytes32)` |
| function | `0xa2ea7c6e` | `getSchema(bytes32)` |
| function | `0x75395e5f` | `getSchemaStates(bytes32)` |
| function | `0x4eabe6dd` | `getSource(bytes32,bytes32)` |
| function | `0xc67716c7` | `getSubject(bytes32)` |
| function | `0x5f7ca598` | `getSubjectSources(bytes32)` |
| function | `0xa3390f57` | `initialState(bytes32)` |
| function | `0xcfe4fd3d` | `isAuthorizedSource(bytes32,bytes32,address)` |
| function | `0xace6d18f` | `isValidState(bytes32,bytes32)` |
| function | `0x4880ab63` | `migrateSubjectPolicy(bytes32,bytes32)` |
| function | `0x8da5cb5b` | `owner()` |
| function | `0xe30c3978` | `pendingOwner()` |
| function | `0x6dd68be0` | `policySuccessor(bytes32)` |
| function | `0x615cca83` | `registerPolicy(bytes32,(bytes32,bytes32,uint16,uint16,uint16,uint32,uint32,uint32,address,address))` |
| function | `0x3df5e5e6` | `registerSchema(bytes32,bytes32[],bytes32)` |
| function | `0xada47907` | `setSubjectActive(bytes32,bool)` |
| function | `0x6b34a958` | `sourceOfSigner(bytes32,address)` |
| function | `0xf2fde38b` | `transferOwnership(address)` |
| event | `0x38d16b8cac22d99fc7c124b9cd0de2d3fa1faef420bfe791d8c362d765e22700` | `OwnershipTransferStarted(address,address)` |
| event | `0x8be0079c531659141344cd1fd0a4f28419497f9722a3daafe3b4186f6b6457e0` | `OwnershipTransferred(address,address)` |
| event | `0x2924cb6ce3b7cbc8a91a699cbee45b3a78e8905eef0d5dd87237c6b97ebfadc1` | `PolicyRegistered(bytes32,bytes32,bytes32,bytes32,uint32,IArkRegistry.Policy)` |
| event | `0x9b9ec72cffada46fe667ffb073feb337ca9b94d85e8ec8a36056230d902e4e99` | `SchemaRegistered(bytes32,bytes32,bytes32[])` |
| event | `0x2cc2197f9db03ff224787c57fac18f9af0212d3b8cf3c38bde63e0f114d8e559` | `SourceConfigured(bytes32,bytes32,address,address,bool,uint64)` |
| event | `0xd44fe85aed712f1c0e2c65c3916892f1fe3c6027d27755dc8db13ee669d81dc7` | `SubjectActiveSet(bytes32,bool)` |
| event | `0xe7abf83b6328469aa84c3089377fec712f54dd749a937ef38143428d95ffd682` | `SubjectCreated(bytes32,address,bytes32,bytes32,bytes32,bytes32)` |
| event | `0x2b8a3f035722e4e88f7ea5582bb47524b2dc7a86d4e1afdab1c4af736e90bc56` | `SubjectPolicyMigrated(bytes32,bytes32,bytes32)` |
| error | `0x86043a59` | `InvalidMigration(bytes32,bytes32)` |
| error | `0xd06b96b1` | `InvalidPolicy()` |
| error | `0xbf37b20e` | `InvalidSchema()` |
| error | `0x8154374b` | `InvalidSource()` |
| error | `0xcfedcfd8` | `PolicyAlreadyExists(bytes32)` |
| error | `0xfdcb428a` | `PolicyHasSuccessor(bytes32,bytes32)` |
| error | `0xf90d6e6b` | `PolicyNotFound(bytes32)` |
| error | `0xb3118caa` | `SchemaAlreadyExists(bytes32)` |
| error | `0x18f7a0d4` | `SchemaNotFound(bytes32)` |
| error | `0x536a5d81` | `SignerAlreadyBound(address,bytes32)` |
| error | `0x6836e072` | `SubjectAlreadyExists(bytes32)` |
| error | `0xa6655847` | `SubjectNotFound(bytes32)` |
| error | `0x2aacfd9f` | `TooManySources(uint256)` |
| error | `0x8e4a23d6` | `Unauthorized(address)` |
| error | `0xd92e233d` | `ZeroAddress()` |

### IArkEvidence

| Kind | Selector | Signature |
|---|---|---|
| function | `0xbd4e13c4` | `EVIDENCE_TYPEHASH()` |
| function | `0xf698da25` | `domainSeparator()` |
| function | `0x84b0196e` | `eip712Domain()` |
| function | `0x4a7221a0` | `getEvidence(bytes32)` |
| function | `0xb33a8120` | `getLatestEvidence(bytes32,bytes32)` |
| function | `0x4df2e5be` | `hashEvidence(bytes32,bytes32,bytes32,bytes32,uint64,uint64,uint256)` |
| function | `0x70247dab` | `latestEvidenceId(bytes32,bytes32)` |
| function | `0x7ecebe00` | `nonces(address)` |
| function | `0x7b103999` | `registry()` |
| function | `0xe1e37836` | `submitEvidence(bytes32,bytes32,bytes32,bytes32,uint64,uint64,uint256,bytes)` |
| event | `0x49059574c98a80ac74b0e99b00c14f9ead81888f2c09dfecee37443e3d00bde0` | `EvidenceSubmitted(bytes32,bytes32,bytes32,address,bytes32,bytes32,uint64,uint64,uint256)` |
| error | `0x7b93d08b` | `DuplicateEvidence(bytes32)` |
| error | `0x8348a9ba` | `EvidenceTTLExceeded(uint256,uint256)` |
| error | `0xee4b1fae` | `InvalidEvidenceHash()` |
| error | `0x1d8af046` | `InvalidNonce(address,uint256,uint256)` |
| error | `0x60c90423` | `InvalidObservationWindow(uint64,uint64)` |
| error | `0x95ef80dc` | `InvalidOutcome(bytes32)` |
| error | `0x11a1e697` | `InvalidRegistry()` |
| error | `0x2c33b568` | `InvalidSignatureLength(uint256)` |
| error | `0xbf4bf5b8` | `InvalidSignatureS()` |
| error | `0xba76ff02` | `InvalidSignatureV(uint8)` |
| error | `0x815e1d64` | `InvalidSigner()` |
| error | `0x88635dd2` | `StaleObservation(uint64,uint64)` |
| error | `0x24b9a9f8` | `SubjectNotActive(bytes32)` |
| error | `0x372aa979` | `UnauthorizedSource(bytes32,address)` |

### IArkStateEngine

| Kind | Selector | Signature |
|---|---|---|
| function | `0x801579c0` | `VERIFIER_GAS_LIMIT()` |
| function | `0xada3a764` | `challenge(bytes32,bytes32)` |
| function | `0xa77e0987` | `evidence()` |
| function | `0x4b02903b` | `expireProposal(bytes32)` |
| function | `0x92584d80` | `finalize(bytes32)` |
| function | `0x430694cf` | `getProposal(bytes32)` |
| function | `0x09648a9d` | `getState(bytes32)` |
| function | `0xfd22e359` | `initializeSubject(bytes32)` |
| function | `0x1aa5ca6e` | `proposeTransition(bytes32,bytes32)` |
| function | `0x7b103999` | `registry()` |
| function | `0x7d89122d` | `resolveChallenge(bytes32,bool)` |
| event | `0xde81a58a784a7404709284d7ac5322286f1584d91db2b340cb4d6f2a7b8911ad` | `ChallengeResolved(bytes32,bytes32,address,bool,uint64,uint64)` |
| event | `0x7130065e94748dc5844c359a625f53049191107704eac024429da21e451e8b26` | `ProposalExpired(bytes32,bytes32,IArkStateEngine.ExpiryReason)` |
| event | `0x5a2d5c14c98e2ef4bacc8d1461ffcc0fb9890567d3a3ea3dc0b59096cffb4f39` | `StateInitialized(bytes32,bytes32)` |
| event | `0xaa7f72cc4e08df35e8f251371d900573f9e8b77fbc4c13368dcbee80e79122cb` | `StateTransitioned(bytes32,bytes32,address,bytes32,bytes32,uint64)` |
| event | `0x420c220598f8dd43af0db003f21e1df502f2b70ae5f3696a4c53766ed289a75b` | `TransitionChallenged(bytes32,bytes32,address,bytes32,uint64)` |
| event | `0x82088bc79c46f0a577538436676def001172cce49f4f4a73c1d909b92dcba62d` | `TransitionProposed(bytes32,bytes32,address,bytes32,uint64,bytes32,bytes32,bytes32,bytes32[],uint8,uint8,uint64,uint64)` |
| error | `0xc4da3f01` | `AlreadyChallenged(bytes32)` |
| error | `0xafc1e9a8` | `ChallengeWindowActive(uint64)` |
| error | `0x7080c4c8` | `ChallengeWindowClosed(uint64)` |
| error | `0x04e79d71` | `FinalizationWindowElapsed(uint64)` |
| error | `0x2b4f6a20` | `InsufficientAgreement(uint256,uint256,uint256)` |
| error | `0x83492b69` | `InsufficientGasForVerifier(uint256,uint256)` |
| error | `0x6bcfe211` | `InsufficientParticipation(uint256,uint256)` |
| error | `0x6a1ee67a` | `InsufficientQuorum(uint256,uint256)` |
| error | `0xdd914b28` | `InvalidModule()` |
| error | `0x2530c046` | `InvalidProposalStatus(bytes32,IArkStateEngine.ProposalStatus)` |
| error | `0x3321d0ce` | `InvalidReasonHash()` |
| error | `0x8df23702` | `InvalidTargetState(bytes32)` |
| error | `0xd6ad034c` | `ProposalAlreadyExists(bytes32)` |
| error | `0x378c7802` | `ProposalNotExpirable(bytes32)` |
| error | `0x1ce3e22e` | `ResolutionWindowClosed(uint64)` |
| error | `0x26f3bd6e` | `StaleProposal(bytes32)` |
| error | `0x24b9a9f8` | `SubjectNotActive(bytes32)` |
| error | `0xa6655847` | `SubjectNotFound(bytes32)` |
| error | `0x9ed09550` | `UnauthorizedChallenger(address)` |
| error | `0x6c3dba3b` | `UnauthorizedResolver(address)` |
| error | `0xb8ac55ac` | `VerifierRejected(address)` |

### IArkHub

| Kind | Selector | Signature |
|---|---|---|
| function | `0xaa3aa460` | `PROTOCOL_VERSION()` |
| function | `0x79ba5097` | `acceptOwnership()` |
| function | `0xa77e0987` | `evidence()` |
| function | `0x8da5cb5b` | `owner()` |
| function | `0xe30c3978` | `pendingOwner()` |
| function | `0x7b103999` | `registry()` |
| function | `0xa8336a06` | `setModules(address,address,address)` |
| function | `0xa930f257` | `stateEngine()` |
| function | `0xf2fde38b` | `transferOwnership(address)` |
| event | `0xbe59b1ad7b24549601b98854029a8be9cd632ee55e4472692aa2542e668496e0` | `ModuleUpdated(bytes32,address,address)` |
| event | `0x38d16b8cac22d99fc7c124b9cd0de2d3fa1faef420bfe791d8c362d765e22700` | `OwnershipTransferStarted(address,address)` |
| event | `0x8be0079c531659141344cd1fd0a4f28419497f9722a3daafe3b4186f6b6457e0` | `OwnershipTransferred(address,address)` |
| error | `0x8e4a23d6` | `Unauthorized(address)` |
| error | `0xd92e233d` | `ZeroAddress()` |

### IArkVerifier

| Kind | Selector | Signature |
|---|---|---|
| function | `0x1657c2c7` | `verify(bytes32,bytes32,bytes32,bytes32,bytes32[])` |
