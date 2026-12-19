# ARK Protocol v0.1 — Storage Layout

Generated from `forge inspect <Contract> storageLayout` (forge 1.10.1, solc 0.8.24, via_ir, optimizer 200)
and the `--json` struct member layout. Re-run both before every deployment and diff against this file.

Constants and immutables use no storage slots:

| Contract | Constant / immutable |
|---|---|
| ArkHub | `PROTOCOL_VERSION = 1` |
| ArkRegistry | `MAX_STATES_PER_SCHEMA = 32`, `MAX_SOURCES_PER_SUBJECT = 16`, `MAX_DURATION = 30 days`, `_MIN_WINDOW = 60` (private) |
| ArkEvidence | `EVIDENCE_TYPEHASH`, `registry`, cached EIP-712 chain id / separator / address |
| ArkStateEngine | `VERIFIER_GAS_LIMIT = 150_000`, `_VERIFIER_GAS_RESERVE = 10_000` (private), `_MAX_FINALIZE_GRACE = 1 hours` (private), `registry`, `evidence` |

## ArkHub

| Slot | Name | Type |
|---|---|---|
| 0 | owner | address |
| 1 | pendingOwner | address |
| 2 | registry | address |
| 3 | evidence | address |
| 4 | stateEngine | address |

## ArkRegistry

| Slot | Name | Type | Purpose |
|---|---|---|---|
| 0 | owner | address | Curates schemas and policies |
| 1 | pendingOwner | address | Two-step ownership transfer |
| 2 | _schemas | mapping(bytes32 => Schema) | Immutable schema header |
| 3 | _schemaStates | mapping(bytes32 => bytes32[]) | Ordered state list (≤ 32) |
| 4 | _allowedStates | mapping(bytes32 => mapping(bytes32 => bool)) | O(1) state membership |
| 5 | _policies | mapping(bytes32 => Policy) | Immutable policies |
| 6 | _successors | mapping(bytes32 => bytes32) | Policy lineage (one successor per version) |
| 7 | _subjects | mapping(bytes32 => Subject) | Subject header |
| 8 | _sources | mapping(bytes32 => mapping(bytes32 => Source)) | Source config per subject |
| 9 | _sourceIds | mapping(bytes32 => bytes32[]) | Ordered source ids per subject (≤ 16, never shrinks) |
| 10 | _signerSource | mapping(bytes32 => mapping(address => bytes32)) | Active signer → source binding |

Struct packing:

| Struct | Slots | Layout |
|---|---|---|
| Schema | 2 | `[0] initialState` · `[1] stateCount u8, exists` |
| Policy | 6 | `[0] schemaId` · `[1] familyId` · `[2] previousPolicyId` · `[3] version u32, minParticipants u16, minAgreeing u16, minAgreementBps u16, minParticipationBps u16, evidenceTTL u32, challengePeriod u32, resolutionTimeout u32` (24 of 32 bytes) · `[4] verifier` · `[5] resolver, exists` |
| Subject | 4 | `[0] creator, createdAt u64, sourceCount u8, active, exists` · `[1] schemaId` · `[2] policyId` · `[3] metadataHash` |
| Source | 1 | `[0] signer, activeSince u64, active, exists` |

## ArkEvidence

| Slot | Name | Type | Purpose |
|---|---|---|---|
| 0 | _records | mapping(bytes32 => EvidenceRecord) | Evidence commitments by evidenceId |
| 1 | latestEvidenceId | mapping(bytes32 => mapping(bytes32 => bytes32)) | Latest evidence per (subject, source) |

There is no nonce storage: the signed `nonce` is signer-chosen and only stored in the record.

| Struct | Slots | Layout |
|---|---|---|
| EvidenceRecord | 6 | `[0] subjectId` · `[1] sourceId` · `[2] evidenceHash` · `[3] outcome` · `[4] signer, observedAt u64, exists` · `[5] validUntil u64, nonce u64` |

Raw payload bytes are never stored on-chain; `evidenceHash` commits to the off-chain payload.

## ArkStateEngine

| Slot | Name | Type | Purpose |
|---|---|---|---|
| 0 | _states | mapping(bytes32 => StateRecord) | Finalized state per subject |
| 1 | _proposals | mapping(bytes32 => Proposal) | Proposal lifecycle |
| 2 | _challengers | mapping(bytes32 => mapping(address => bool)) | Stakeholders that already challenged a proposal (one challenge each) |
| 3 | _pausedDuration | mapping(bytes32 => uint64) | Cumulative seconds spent in `Challenged` status across dismissals |

| Struct | Slots | Layout |
|---|---|---|
| StateRecord | 3 | `[0] currentState` · `[1] version u64, lastTransitionAt u64, initialized` · `[2] lastTransitionId` |
| Proposal | 7 | `[0] subjectId` · `[1] policyId` · `[2] fromState` · `[3] toState` · `[4] evidenceRoot` · `[5] subjectVersion u64, proposedAt u64, challengeDeadline u64, expiresAt u64` · `[6] proposer, challengedAt u64, status u8, participants u8, agreeing u8` |

`Proposal` keeps the propose-time snapshot (`evidenceRoot`, `participants`, `agreeing`). The set used
at finalization is only emitted in `StateTransitioned`; it is not stored.

## Storage isolation

All protocol state is keyed by `subjectId` (or by ids derived from it). There is no global counter
written by every subject operation, so unrelated subjects do not contend on the same slots. Since
the per-signer nonce was removed, no slot written on the hot path is shared across subjects: a
signer serving several subjects writes only that subject's `latestEvidenceId` and its own records.
No correctness property depends on Monad parallel-execution behaviour.

## Deployment review

1. `forge inspect <Contract> storageLayout` and `--json` for every contract; diff against this file.
2. Confirm compiler settings (solc 0.8.24, via_ir, optimizer 200) match `foundry.toml`.
3. Record bytecode hashes in the deployment manifest.
