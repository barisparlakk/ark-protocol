# ARK Protocol — External Interfaces (ABI v1)

> **Status: ABI v1 (final candidate for the freeze).** This is the surface the SDK, indexer and frontend build on. The
> Solidity interfaces in `src/interfaces/` are the source of truth; every contract inherits its
> interface, so the compiled ABI cannot drift from them. Selectors are listed in the appendix.

Core primitive: **Evidence → Policy → State Transition**. Evidence is signed off-chain by authorized
sources (EIP-712), committed on-chain (hash + metadata), aggregated by the subject's policy, and a
state transition becomes final only after a challenge window and a re-check of the evidence.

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
| Subject creator | Configure sources, (de)activate the subject, migrate the subject to a newer policy version, challenge. | Fully trusted for its own subject: it chooses who may attest, and migration supersedes every pending proposal at once (a unilateral veto, see N-13 below). |
| Source signer | Sign evidence for its source; challenge proposals of its subject while active. | One signer can back at most one active source per subject. |
| Policy resolver | Resolve challenges: `upholdChallenge` → Rejected, `dismissChallenge` → back to Pending. **Cannot challenge**, even if it is also the creator or a source signer: accuser and judge are always different parties. | Trusted arbiter. Liveness: if it does not act within `resolutionTimeout`, the challenged proposal expires (fails closed). |
| Anyone | Relay evidence, propose, finalize, expire. | Permissionless; cannot choose which evidence counts. |
| Hub owner | Update module addresses in the directory. | Deployer must give hub and registry the same owner (they are separate admins). |

There is no token, no bond and no on-chain arbitration. Challenge spam is bounded by restricting
challengers to subject stakeholders, allowing each stakeholder one challenge per proposal, and
accepting no challenge once the effective challenge deadline (`proposedAt + challengePeriod + pausedDuration`)
has passed.

### Accepted as is in v1 (documented trust and liveness properties)

- **Resolver liveness (N-04).** While the resolver is silent, any single stakeholder (for example an
  outvoted source) can turn every proposal into `Expired(ResolverTimeout)`, one round per fresh
  observation. The creator's remedy is to deactivate the griefing source (which removes its right
  to challenge) or to migrate to a policy version with another resolver. Monitor resolver liveness
  off-chain.
- **Gated challengers, no watchtowers (N-05).** Only the subject creator and active source signers
  can challenge. Consumers, watchtowers, the proposer and recently rotated-out signers cannot.
  Consumers that rely on a subject depend on its creator (and on the finalize-time evidence
  re-check) for dispute coverage; arrange an off-chain channel to the creator if needed.
- **`sourceId` names a slot, not an operator (N-08).** The 16-source cap counts every `sourceId`
  ever configured and never shrinks. After 16 ids, a new operator can only reuse a retired id with
  a new signer. Indexers must identify an operator epoch by `(sourceId, signer, activeSince)`, not
  by `sourceId` alone.
- **Deactivation pauses, it does not cancel (N-12).** Proposals created before `setSubjectActive(false)`
  can finalize after reactivation if still within `expiresAt` and the evidence re-check passes.
  The creator's cancel tools are a challenge before the original deadline, a policy migration, or
  keeping the subject inactive past `expiresAt`.
- **Policy migration is a creator veto (N-13).** `migrateSubjectPolicy` supersedes every pending or
  challenged proposal immediately. "The creator is fully trusted for its subject" includes this
  unilateral veto. Migration is one-way (strictly higher version in the same family).
- **`minParticipants` and minority lapse-timing.** When `minParticipationBps = 0`, `minParticipants`
  is the collusion threshold: that many keys reporting first after a transition can carry a proposal
  at propose time (the finalize re-check then requires the same majority over everything reported by
  the deadline). Even with `minParticipationBps > 0`, if `minParticipationBps * minAgreementBps <= 50_000_000`
  and nobody calls `expireProposal` when dissent blocks a proposal at `challengeDeadline`, a minority
  could still finalize during a brief lapse in honest sources' evidence inside `[challengeDeadline, expiresAt]`.
  Register policies with `minParticipationBps * minAgreementBps > 50_000_000` (and/or `minAgreeing > activeSources / 2`),
  keep `evidenceTTL` close to `challengePeriod`, and run a keeper to call `expireProposal` on blocked
  proposals once `challengeDeadline` passes.

## Aggregation rule (normative)

The rule is applied twice: by `proposeTransition` and again by `finalize`, over the evidence on
record at each moment. On each run the engine iterates the subject's sources (registration
order, at most `MAX_SOURCES_PER_SUBJECT = 16`) and, for each **active** source, reads that source's
**latest** evidence. The evidence is **counted** iff all of:

1. it was signed by the source's current signer;
2. `observedAt > state.lastTransitionAt` (strictly after the last finalized transition);
3. `observedAt > source.activeSince` (strictly after the source's last configuration change);
4. `validUntil >= block.timestamp`;
5. `validUntil - observedAt <= policy.evidenceTTL` for the subject's **current** policy;
6. its signer has not already been counted (defensive; the registry already enforces this).

`participants` = counted evidence; `agreeing` = counted evidence with `outcome == toState`;
`activeSources` = active sources of the subject (with or without evidence). The set passes iff,
checked in this order:

1. `participants >= minParticipants`, else `InsufficientParticipation(participants, minParticipants)`;
2. `minParticipationBps == 0` or `participants * 10_000 >= activeSources * minParticipationBps`,
   else `InsufficientParticipationShare(participants, activeSources, minParticipationBps)`;
3. `agreeing >= minAgreeing`, else `InsufficientQuorum(agreeing, minAgreeing)`;
4. `agreeing * 10_000 >= participants * minAgreementBps`, else
   `InsufficientAgreement(agreeing, participants, minAgreementBps)`.

Policies require `minAgreementBps > 5000`, so at most one target state can satisfy the rule for a
given evidence snapshot.

**Finalize re-check.** `finalize` re-runs the rule with the same floor (`state.lastTransitionAt`,
unchanged since the proposal, otherwise it would be superseded) and the same policy. Dissent
reported during the challenge window, evidence whose `validUntil` passed, and sources revoked or
rotated after the proposal are therefore all taken into account, and `finalize` reverts with the
threshold errors above if the set no longer passes. Calling `finalize` on a failing set leaves the
proposal `Pending` (so it can finalize later within `expiresAt` if fresh evidence supports it again),
while anyone can immediately close a blocked `Pending` proposal at or after `challengeDeadline` via
`expireProposal` (`ExpiryReason.FinalizationWindowElapsed`). Sources must report at least once per
`evidenceTTL` (policy validation guarantees `evidenceTTL >= challengePeriod`) or their proposals
cannot finalize.

Example (API health, 3 monitors, policy 2 / 2 / 6000): 2 OFFLINE + 1 HEALTHY → `OFFLINE` passes
(2 agreeing, 6666 bps), `HEALTHY` fails with `InsufficientQuorum(1, 2)`.

The committed evidence set is every counted evidence id (agreeing and dissenting), in source order.
`evidenceRoot = keccak256(abi.encode(evidenceIds))`. The propose-time set is emitted in
`TransitionProposed` and stored in `Proposal`; the finalize-time set is emitted in
`StateTransitioned`. If the two roots differ and the policy has a verifier, `finalize` calls it again
on the finalize-time set (same `proposalId`), and may revert with `VerifierRejected` or
`InsufficientGasForVerifier`.

## Proposal lifecycle (normative)

The challenge clock **pauses while a proposal is `Challenged`**: `pausedDuration` accumulates
`now - challengedAt` across dismissals, and the **effective challenge deadline** is
`D = proposedAt + challengePeriod + pausedDuration`. The post-deadline finalization grace is
capped at `grace = min(evidenceTTL, 1 hours)` (`_MAX_FINALIZE_GRACE = 3600` seconds).

```
            challenge (stakeholder, not the resolver, once per stakeholder, now < D)
  Pending ───────────────────────────────────────────────▶ Challenged
     │  ▲                                                     │
     │  └──── dismissChallenge, now <= resolveBy ─────────────┤  (pausedDuration += now - challengedAt,
     │                                                         │   challengeDeadline = max(D, now),
     │                                                         │   expiresAt = challengeDeadline + grace)
     │        upholdChallenge,  now <= resolveBy ─────────────▶ Rejected
     │        expireProposal,   now >  resolveBy ─────────────▶ Expired(ResolverTimeout)
     │
     ├── finalize, challengeDeadline <= now <= expiresAt, evidence re-check passes ─▶ Finalized
     ├── expireProposal, now > expiresAt ─────────────────────▶ Expired(FinalizationWindowElapsed)
     ├── expireProposal, now >= challengeDeadline & agg fails ▶ Expired(FinalizationWindowElapsed)
     └── expireProposal, version or policy moved (also from Challenged) ─▶ Expired(Superseded)
```

- Initially `pausedDuration = 0`, `challengeDeadline = proposedAt + challengePeriod`, and
  `expiresAt = challengeDeadline + min(evidenceTTL, 1 hours)`.
  `resolveBy = challengedAt + resolutionTimeout`, where `challengedAt` is the **latest** challenge.
- Pausing the clock guarantees every honest stakeholder the full `challengePeriod` of `Pending`
  time, even if allied keys submit junk challenges that take the resolver up to `resolutionTimeout`
  to dismiss. After a dismissal, any stakeholder that has not challenged this proposal yet may
  still challenge while `now < D`. The same stakeholder challenging twice reverts `AlreadyChallenged`.
- Worst-case delay: each challenge can pause the clock for at most `resolutionTimeout` seconds
  (after which `expireProposal` closes the proposal with `ResolverTimeout`). For a fixed stakeholder
  set of `K` eligible challengers (`K <= 17`: the subject creator plus up to 16 active source
  signers, excluding the resolver), finalization is delayed by at most
  `challengePeriod + K * resolutionTimeout` after proposing (creator-initiated signer rotations are
  trusted under the subject trust model, as the creator already holds deactivation and migration vetoes).
- `finalize` also requires the subject to be active, the proposal not superseded
  (`subjectVersion`, `fromState` and `policyId` still current), and the evidence re-check to pass;
  otherwise it reverts. A superseded proposal can be expired.
- A `Pending` proposal at or after `challengeDeadline` whose finalize-time evidence re-aggregation
  currently fails can be closed immediately by anyone via `expireProposal` (reusing
  `ExpiryReason.FinalizationWindowElapsed`), preventing dormant proposals from finalizing later on
  brand-new evidence with a 0-second challenge window.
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
EIP-2098 64-byte signatures and `v ∈ {0, 1}` are rejected.

`nonce` is a **signer-chosen** value with no on-chain ordering: any value up to `type(uint64).max`
is accepted (larger values revert `NonceOutOfRange`), and values may repeat or go backwards. It only
makes otherwise identical payloads distinct. An item that can never land (expired, subject
deactivated, TTL shortened by a migration) does not block any later item of the same signer.

Replay protection rests on:
1. strictly increasing `observedAt` per (subject, source): an item not newer than the source's
   latest reverts `StaleObservation`;
2. the signer/source binding: the recovered signer must be the source's current authorized signer;
3. `evidenceId` uniqueness: relaying an item that is already recorded returns its id with no state
   change and no event (idempotent relay); it can never move the source's latest pointer back.

`evidenceId = keccak256(abi.encode(digest, signer))`.

---

## IArkRegistry

### Structs

| Struct | Fields | Notes |
|---|---|---|
| `Schema` | `bytes32 initialState, uint8 stateCount, bool exists` | Immutable. State list via `getSchemaStates`. |
| `PolicyConfig` | `bytes32 schemaId, bytes32 previousPolicyId, uint16 minParticipants, uint16 minAgreeing, uint16 minAgreementBps, uint16 minParticipationBps, uint32 evidenceTTL, uint32 challengePeriod, uint32 resolutionTimeout, address verifier, address resolver` | Input to `registerPolicy`. |
| `Policy` | `bytes32 schemaId, bytes32 familyId, bytes32 previousPolicyId, uint32 version, uint16 minParticipants, uint16 minAgreeing, uint16 minAgreementBps, uint16 minParticipationBps, uint32 evidenceTTL, uint32 challengePeriod, uint32 resolutionTimeout, address verifier, address resolver, bool exists` | Immutable. `familyId` = id of version 1 of the lineage. `minParticipationBps`: participants / active sources, 0 = disabled. |
| `Subject` | `address creator, uint64 createdAt, uint8 sourceCount, bool active, bool exists, bytes32 schemaId, bytes32 policyId, bytes32 metadataHash` | `policyId` changes only through migration. |
| `Source` | `address signer, uint64 activeSince, bool active, bool exists` | `activeSince` = time of last `configureSource`. |
| `SourceInfo` | `bytes32 sourceId, address signer, uint64 activeSince, bool active` | Row of `getSubjectSources`. |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `MAX_STATES_PER_SCHEMA() → uint256` | view | 32. |
| `MAX_SOURCES_PER_SUBJECT() → uint256` | view | 16. Total sourceIds ever configured per subject. |
| `MAX_DURATION() → uint256` | view | 30 days; cap for TTL, challenge period, resolution timeout. The 60 s minimum window (`_MIN_WINDOW`, applied to `challengePeriod` and `resolutionTimeout`) is a private constant. |
| `owner() / pendingOwner() → address` | view | |
| `transferOwnership(address newOwner)` | owner | Starts two-step transfer; `address(0)` cancels. |
| `acceptOwnership()` | pending owner | Completes transfer. |
| `registerSchema(bytes32 schemaId, bytes32[] stateIds, bytes32 initialState_)` | owner | 1–32 unique non-zero states; `initialState_` must be one of them. |
| `registerPolicy(bytes32 policyId, PolicyConfig config)` | owner | Validates `1 <= minAgreeing <= minParticipants <= 16`, `5000 < minAgreementBps <= 10000`, `minParticipationBps <= 10000`, `60 <= challengePeriod <= 30 days`, `challengePeriod <= evidenceTTL <= 30 days`, `60 <= resolutionTimeout <= 30 days`, resolver non-zero, verifier zero or a contract (else `InvalidPolicy` / `ZeroAddress`). Non-zero `previousPolicyId` → same schema, no existing successor, `version = prev + 1`. |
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
| `getSubjectSources(bytes32 subjectId) → SourceInfo[]` | view | All sources ever configured (≤ 16), registration order. A `sourceId` is a slot that can be reused by another operator (N-08). |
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
| `EvidenceRecord` | `bytes32 subjectId, bytes32 sourceId, bytes32 evidenceHash, bytes32 outcome, address signer, uint64 observedAt, bool exists, uint64 validUntil, uint64 nonce` | Field order follows storage packing. `nonce` is the signer-chosen value, stored as uint64 (signed as uint256, must fit in uint64). |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `EVIDENCE_TYPEHASH() → bytes32` | view | See EIP-712 section. |
| `registry() → IArkRegistry` | view | |
| `domainSeparator() → bytes32` | view | Cached; recomputed on chain-id change. |
| `eip712Domain() → (bytes1, string, string, uint256, address, bytes32, uint256[])` | view | EIP-5267; fields `0x0f`. |
| `hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce) → bytes32` | view | EIP-712 digest to sign. |
| `submitEvidence(bytes32 subjectId, bytes32 sourceId, bytes32 evidenceHash, bytes32 outcome, uint64 observedAt, uint64 validUntil, uint256 nonce, bytes signature) → bytes32 evidenceId` | anyone (relay) | Checks in order: subject active; `evidenceHash != 0`; `outcome` is a schema state; `nonce <= type(uint64).max`; signature well-formed; signer authorized for `sourceId`. If the `evidenceId` is already recorded, returns it (no state change, no event — even past `validUntil` or after a TTL-shortening migration). Otherwise: `createdAt <= observedAt <= now <= validUntil`; `validUntil - observedAt <= policy TTL`; `observedAt` strictly newer than the source's latest. Sets the source's latest pointer. |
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
`NonceOutOfRange(uint256 nonce)`.

## IArkStateEngine

### Types

| Type | Values / fields |
|---|---|
| `enum ProposalStatus` | `None(0), Pending(1), Challenged(2), Finalized(3), Rejected(4), Expired(5)` |
| `enum ExpiryReason` | `None(0), Superseded(1), FinalizationWindowElapsed(2), ResolverTimeout(3)` |
| `struct StateRecord` | `bytes32 currentState, uint64 version, uint64 lastTransitionAt, bool initialized, bytes32 lastTransitionId` |
| `struct Proposal` | `bytes32 subjectId, bytes32 policyId, bytes32 fromState, bytes32 toState, bytes32 evidenceRoot, uint64 subjectVersion, uint64 proposedAt, uint64 challengeDeadline, uint64 expiresAt, address proposer, uint64 challengedAt, ProposalStatus status, uint8 participants, uint8 agreeing` — propose-time snapshot; `challengedAt` = latest challenge; effective challenge deadline = `proposedAt + policy.challengePeriod + pausedDuration`; `expiresAt = challengeDeadline + min(evidenceTTL, 1 hours)` |

### Functions

| Function | Access | Semantics |
|---|---|---|
| `VERIFIER_GAS_LIMIT() → uint256` | view | 150 000 gas forwarded to the verifier. |
| `registry() → IArkRegistry`, `evidence() → IArkEvidence` | view | |
| `initializeSubject(bytes32 subjectId)` | anyone | Idempotent; emits `StateInitialized` once. Done implicitly by the first proposal. |
| `proposeTransition(bytes32 subjectId, bytes32 toState) → bytes32 proposalId` | anyone | Applies the aggregation rule, then the optional verifier. |
| `challenge(bytes32 proposalId, bytes32 reasonHash)` | creator, active source signer; never the policy resolver | Proposal Pending, `now < proposedAt + challengePeriod + pausedDuration` (effective deadline, else `ChallengeWindowClosed(effectiveDeadline)`), once per stakeholder per proposal (`AlreadyChallenged`), `reasonHash != 0`. |
| `upholdChallenge(bytes32 proposalId)` | policy resolver | Challenged → Rejected (terminal). Only while `now <= resolveBy`. Uses the resolver of the proposal's policy. |
| `dismissChallenge(bytes32 proposalId)` | policy resolver | Challenged → Pending; adds `now - challengedAt` to `pausedDuration`, sets `challengeDeadline = max(proposedAt + challengePeriod + pausedDuration, now)`, `expiresAt = challengeDeadline + min(evidenceTTL, 1 hours)`. Only while `now <= resolveBy`. |
| `finalize(bytes32 proposalId)` | anyone | `challengeDeadline <= now <= expiresAt`, subject active, not superseded, evidence re-check passes (threshold errors), verifier re-called if the evidence root changed. Bumps `version`. |
| `expireProposal(bytes32 proposalId)` | anyone | Pending/Challenged → Expired with the first matching reason: Superseded; FinalizationWindowElapsed (Pending and `now > expiresAt`, or `now >= challengeDeadline` and re-aggregation fails); ResolverTimeout (Challenged and `now > resolveBy`). Reverts `ProposalNotExpirable` otherwise. |
| `getState(bytes32 subjectId) → StateRecord` | view | Uninitialized subject: initial state, version 0, `initialized = false`. Unknown subject: `SubjectNotFound`. **Only finalized state is ever returned.** |
| `getProposal(bytes32 proposalId) → Proposal` | view | Zeroed (`status = None`) if unknown. |

### Events

| Event | Indexed | Notes |
|---|---|---|
| `StateInitialized(bytes32 subjectId, bytes32 initialState)` | subjectId | |
| `TransitionProposed(bytes32 proposalId, bytes32 subjectId, address proposer, bytes32 policyId, uint64 subjectVersion, bytes32 fromState, bytes32 toState, bytes32 evidenceRoot, bytes32[] evidenceIds, uint8 agreeing, uint8 participants, uint64 challengeDeadline, uint64 expiresAt)` | proposalId, subjectId, proposer | Full committed evidence set. |
| `TransitionChallenged(bytes32 proposalId, bytes32 subjectId, address challenger, bytes32 reasonHash, uint64 resolveBy)` | proposalId, subjectId, challenger | |
| `ChallengeResolved(bytes32 proposalId, bytes32 subjectId, address resolver, bool challengeUpheld, uint64 challengeDeadline, uint64 expiresAt)` | proposalId, subjectId, resolver | `upholdChallenge` emits `challengeUpheld = true` (rejection); `dismissChallenge` emits `false`. Deadlines are the post-resolution values. |
| `ProposalExpired(bytes32 proposalId, bytes32 subjectId, ExpiryReason reason)` | proposalId, subjectId | |
| `StateTransitioned(bytes32 subjectId, bytes32 proposalId, address finalizer, bytes32 previousState, bytes32 newState, uint64 version, bytes32 evidenceRoot, bytes32[] evidenceIds, uint8 agreeing, uint8 participants)` | subjectId, proposalId, finalizer | Finalize-time evidence set that passed the re-check, in source order; `evidenceRoot = keccak256(abi.encode(evidenceIds))`. May differ from the proposal's set. |

### Errors

`InvalidModule()`, `SubjectNotFound(bytes32)`, `SubjectNotActive(bytes32)`, `InvalidTargetState(bytes32 toState)`,
`InsufficientParticipation(uint256 participants, uint256 required)`,
`InsufficientParticipationShare(uint256 participants, uint256 activeSources, uint16 minParticipationBps)`,
`InsufficientQuorum(uint256 agreeing, uint256 required)`,
`InsufficientAgreement(uint256 agreeing, uint256 participants, uint256 requiredBps)`, `ProposalAlreadyExists(bytes32)`,
`InsufficientGasForVerifier(uint256 available, uint256 required)`, `VerifierRejected(address verifier)`,
`InvalidProposalStatus(bytes32 proposalId, ProposalStatus status)`, `InvalidReasonHash()`, `UnauthorizedChallenger(address)`,
`AlreadyChallenged(bytes32)` (same stakeholder twice), `ChallengeWindowClosed(uint64 challengeDeadline)` (effective paused-clock deadline), `UnauthorizedResolver(address)`,
`ResolutionWindowClosed(uint64 resolveBy)`, `ChallengeWindowActive(uint64 challengeDeadline)`,
`FinalizationWindowElapsed(uint64 expiresAt)`, `StaleProposal(bytes32)`, `ProposalNotExpirable(bytes32)`.

## IArkVerifier

`verify(bytes32 proposalId, bytes32 subjectId, bytes32 fromState, bytes32 toState, bytes32[] evidenceIds) view → bool`

Called by `proposeTransition` on the propose-time set, and by `finalize` (same `proposalId`) on the
finalize-time set when its root differs from the proposal's. A verifier must judge the
`evidenceIds` it is given.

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
| Sources per subject | 16 | `configureSource`, `getSubjectSources`, `proposeTransition` and `finalize` loops (+ 16×16 signer dedupe) |
| Durations | ≤ 30 days | TTL, challenge period, resolution timeout; challenge period ≥ 60 s; resolution timeout ≥ 60 s; TTL ≥ challenge period; finalization grace `expiresAt - challengeDeadline` ≤ 1 hour (`min(evidenceTTL, 3600)`) |
| Verifier gas | 150 000 | `proposeTransition`, `finalize` (changed evidence set only) |
| Worst-case `proposeTransition` (16 sources, isolated tx) | ≈ 712k gas | `test_proposeTransition_maxSourcesGas` with `--isolate` |
| `finalize` (16 sources, unchanged set, no verifier) | ≈ 540k gas | `test_finalize_maxSourcesGas` with `--isolate` |
| `finalize` (16 sources, changed set, verifier burning 140k) | ≈ 691k gas | `test_finalize_maxSourcesGas_changedSetWithVerifier` with `--isolate` |

## Indexer and integration notes (ABI v1)

Non-breaking details frozen in ABI v1 that indexers, SDKs, and custom verifiers should account for:

- **Error bps parameter width:** `InsufficientParticipationShare(uint256, uint256, uint16)` encodes its threshold as `uint16`, whereas `InsufficientAgreement(uint256, uint256, uint256)` encodes it as `uint256`.
- **Struct vs. event field order:** `Proposal` stores `(uint8 participants, uint8 agreeing)`, whereas `TransitionProposed` and `StateTransitioned` emit `(uint8 agreeing, uint8 participants)`. Decode by field name rather than position.
- **Private state and constants:** `_challengers`, `_pausedDuration`, `_MAX_FINALIZE_GRACE` (1 hour), and `_MIN_WINDOW` (60 s) have no public getters in ABI v1. Frontends checking whether a stakeholder already challenged a proposal should replay `TransitionChallenged` logs or simulate `challenge()`.
- **Pairing challenge and resolution logs:** A proposal can emit multiple `TransitionChallenged` / `ChallengeResolved` pairs. `ChallengeResolved` does not carry `challenger`, but at most one challenge is active at a time, so log order uniquely pairs each `ChallengeResolved` with the immediately preceding `TransitionChallenged`. `challenge`, `upholdChallenge`, and `dismissChallenge` do not check `_isSuperseded`, so they may emit logs on an already-superseded proposal until `expireProposal` closes it (`finalize` still reverts `StaleProposal`).
- **Zero-slack boundary (`evidenceTTL == challengePeriod`):** Valid at registration, but unless evidence submission and `proposeTransition` land in the same second with full TTL and `finalize` lands at exact `challengeDeadline`, sources must re-attest during the challenge window for `finalize` to succeed.
- **Verifier `getProposal` visibility:** During `proposeTransition`, `_callVerifier` executes before `_proposals[proposalId]` is written (`getProposal(proposalId).status == None`). During `finalize` (on a changed evidence set), `getProposal(proposalId).status == Pending`. Custom verifiers must not assume `getProposal` is populated on the first call.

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
| function | `0x060c07b5` | `registerPolicy(bytes32,(bytes32,bytes32,uint16,uint16,uint16,uint16,uint32,uint32,uint32,address,address))` |
| function | `0x3df5e5e6` | `registerSchema(bytes32,bytes32[],bytes32)` |
| function | `0xada47907` | `setSubjectActive(bytes32,bool)` |
| function | `0x6b34a958` | `sourceOfSigner(bytes32,address)` |
| function | `0xf2fde38b` | `transferOwnership(address)` |
| event | `0x38d16b8cac22d99fc7c124b9cd0de2d3fa1faef420bfe791d8c362d765e22700` | `OwnershipTransferStarted(address,address)` |
| event | `0x8be0079c531659141344cd1fd0a4f28419497f9722a3daafe3b4186f6b6457e0` | `OwnershipTransferred(address,address)` |
| event | `0x8b65afb725b2cb72d9e95b6d9dcf79e656b9f856fbc5ddcc32a74e4f41aba600` | `PolicyRegistered(bytes32,bytes32,bytes32,bytes32,uint32,IArkRegistry.Policy)` |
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
| function | `0x7b103999` | `registry()` |
| function | `0xe1e37836` | `submitEvidence(bytes32,bytes32,bytes32,bytes32,uint64,uint64,uint256,bytes)` |
| event | `0x49059574c98a80ac74b0e99b00c14f9ead81888f2c09dfecee37443e3d00bde0` | `EvidenceSubmitted(bytes32,bytes32,bytes32,address,bytes32,bytes32,uint64,uint64,uint256)` |
| error | `0x8348a9ba` | `EvidenceTTLExceeded(uint256,uint256)` |
| error | `0xee4b1fae` | `InvalidEvidenceHash()` |
| error | `0x60c90423` | `InvalidObservationWindow(uint64,uint64)` |
| error | `0x95ef80dc` | `InvalidOutcome(bytes32)` |
| error | `0x11a1e697` | `InvalidRegistry()` |
| error | `0x2c33b568` | `InvalidSignatureLength(uint256)` |
| error | `0xbf4bf5b8` | `InvalidSignatureS()` |
| error | `0xba76ff02` | `InvalidSignatureV(uint8)` |
| error | `0x815e1d64` | `InvalidSigner()` |
| error | `0x6c8ceefd` | `NonceOutOfRange(uint256)` |
| error | `0x88635dd2` | `StaleObservation(uint64,uint64)` |
| error | `0x24b9a9f8` | `SubjectNotActive(bytes32)` |
| error | `0x372aa979` | `UnauthorizedSource(bytes32,address)` |

### IArkStateEngine

| Kind | Selector | Signature |
|---|---|---|
| function | `0x801579c0` | `VERIFIER_GAS_LIMIT()` |
| function | `0xada3a764` | `challenge(bytes32,bytes32)` |
| function | `0xc8904fcc` | `dismissChallenge(bytes32)` |
| function | `0xa77e0987` | `evidence()` |
| function | `0x4b02903b` | `expireProposal(bytes32)` |
| function | `0x92584d80` | `finalize(bytes32)` |
| function | `0x430694cf` | `getProposal(bytes32)` |
| function | `0x09648a9d` | `getState(bytes32)` |
| function | `0xfd22e359` | `initializeSubject(bytes32)` |
| function | `0x1aa5ca6e` | `proposeTransition(bytes32,bytes32)` |
| function | `0x7b103999` | `registry()` |
| function | `0x676f482e` | `upholdChallenge(bytes32)` |
| event | `0xde81a58a784a7404709284d7ac5322286f1584d91db2b340cb4d6f2a7b8911ad` | `ChallengeResolved(bytes32,bytes32,address,bool,uint64,uint64)` |
| event | `0x7130065e94748dc5844c359a625f53049191107704eac024429da21e451e8b26` | `ProposalExpired(bytes32,bytes32,IArkStateEngine.ExpiryReason)` |
| event | `0x5a2d5c14c98e2ef4bacc8d1461ffcc0fb9890567d3a3ea3dc0b59096cffb4f39` | `StateInitialized(bytes32,bytes32)` |
| event | `0xb0e416837ca00e8b95b1706d7dfe1c22deff19507d0faf4db450d8ba7c6ba05b` | `StateTransitioned(bytes32,bytes32,address,bytes32,bytes32,uint64,bytes32,bytes32[],uint8,uint8)` |
| event | `0x420c220598f8dd43af0db003f21e1df502f2b70ae5f3696a4c53766ed289a75b` | `TransitionChallenged(bytes32,bytes32,address,bytes32,uint64)` |
| event | `0x82088bc79c46f0a577538436676def001172cce49f4f4a73c1d909b92dcba62d` | `TransitionProposed(bytes32,bytes32,address,bytes32,uint64,bytes32,bytes32,bytes32,bytes32[],uint8,uint8,uint64,uint64)` |
| error | `0xc4da3f01` | `AlreadyChallenged(bytes32)` |
| error | `0xafc1e9a8` | `ChallengeWindowActive(uint64)` |
| error | `0x7080c4c8` | `ChallengeWindowClosed(uint64)` |
| error | `0x04e79d71` | `FinalizationWindowElapsed(uint64)` |
| error | `0x2b4f6a20` | `InsufficientAgreement(uint256,uint256,uint256)` |
| error | `0x83492b69` | `InsufficientGasForVerifier(uint256,uint256)` |
| error | `0x6bcfe211` | `InsufficientParticipation(uint256,uint256)` |
| error | `0x4967c93e` | `InsufficientParticipationShare(uint256,uint256,uint16)` |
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
