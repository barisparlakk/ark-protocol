# ARK Protocol v0.1 — Storage Layout

This document records the intended logical storage layout. Exact compiler-assigned slots must be checked from the compiled build-info output before deployment.

## ArkHub

| Variable | Type | Purpose |
|---|---|---|
| owner | address | Module administration |
| PROTOCOL_VERSION | uint256 constant | Protocol version |
| registry | address | Registry module |
| evidence | address | Evidence module |
| stateEngine | address | State engine module |

## ArkRegistry

| Mapping | Key | Value | Purpose |
|---|---|---|---|
| schemas | schemaId | Schema | Immutable schema definition |
| allowedStates | schemaId, stateId | bool | Valid states for schema |
| policies | policyId | Policy | Immutable policy configuration |
| subjects | subjectId | Subject | Subject metadata and ownership |
| sources | subjectId, sourceId | Source | Authorized signer identity |

## ArkEvidence

| Mapping | Key | Value | Purpose |
|---|---|---|---|
| nonces | signer | uint256 | EIP-712 replay protection |
| evidenceRecords | evidenceId | EvidenceRecord | On-chain evidence commitment |
| digestUsed | digest | bool | Duplicate signed payload protection |

Raw payload bytes are intentionally not stored on-chain. `evidenceHash` commits to the off-chain payload.

## ArkStateEngine

| Mapping | Key | Value | Purpose |
|---|---|---|---|
| states | subjectId | StateRecord | Current finalized state |
| proposals | proposalId | Proposal | Transition lifecycle |
| subjectProposalNonce | subjectId | uint256 | Unique proposal derivation |

## Storage isolation

State is keyed by `subjectId`; there is no global state counter updated during every subject operation. This is intended to reduce unrelated storage contention under Monad's parallel execution model.

## Deployment review

Before deploying:
1. Run `forge build --build-info`.
2. Inspect compiler storage-layout output for every contract.
3. Confirm no unexpected slot packing or layout changes.
4. Record compiler version and bytecode hashes in the deployment manifest.
