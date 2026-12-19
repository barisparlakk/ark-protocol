# ARK Protocol v0.1: Security Review, Pass 1

Commit reviewed: `3cf767b` (baseline scaffold). Scope: `src/**`, `test/ArkProtocol.t.sol`, `README.md`, `docs/storage-layout.md`.
Method: manual line-by-line read, Foundry PoC tests (`security/poc/ArkPass1PoC.t.sol`), Slither 0.11.6. See `security/README.md`.

Each finding is labeled **Verified (PoC)**, **Verified (read)** or **Hypothesis**. Every PoC test passes on `3cf767b` while the issue is present. Line references are to `3cf767b`.

This is not an audit. See `security/README.md`.

---

## 1. ABI and signing-format impact (triage table)

The ABI freezes after Worker A's hardening pass, so this table comes first. "Typehash" means the EIP-712 `Evidence` struct changes, which breaks every off-chain signer and SDK.

| ID | Severity | Title | Fix changes ABI? | What changes |
|---|---|---|---|---|
| C-01 | Critical | Free, repeatable challenges and no resolver timeout freeze any subject | **Yes** | `challenge` gains a bond (`payable`) or gating; new `ProposalStatus` value or timeout fields; `resolveDispute` semantics; new/changed events |
| H-01 | High | Proposer cherry-picks evidence; `minAgreementBps` is meaningless | **Yes** (recommended fix) | Registry needs an active-source count view (`activeSourceCount(subjectId)`); the agreement denominator changes |
| H-02 | High | Evidence is reusable and not bound to subject version, so stale evidence rolls state back; expiry is not rechecked at finalize | **Depends on variant** | (A) `observedAt` floor kept in a private mapping, plus a proposal-age cap in `finalize`: **no ABI change**. (B) Floor stored in `StateRecord`: **yes** (`getState` return changes). (C) Recheck evidence at finalize: **yes** (ids must be stored, or `finalize` takes them). (D) `subjectVersion` in the EIP-712 struct: **typehash change** |
| H-03 | High | Revoked or rotated source evidence still counts | **Propose-time: no. Finalize-time: yes** | Propose-time recheck is internal (optionally a new error). A finalize-time recheck needs stored evidence ids or a new `finalize` signature |
| H-04 | High | `subjectId` squatting by front-running `createSubject` | **Yes** | `createSubject` derives the id (e.g. `keccak256(msg.sender, salt)`) and returns it |
| M-01 | Medium | `challengePeriod = 0` (and very short windows) accepted | No (validation) | Possibly a protocol constant `MIN_CHALLENGE_PERIOD` |
| M-02 | Medium | Global sequential per-signer nonce: cross-subject blocking, re-sign race, no cancel | **Yes** | `nonces(address)` becomes per-(signer, subject) or an unordered bitmap; add `invalidateNonce(...)`. Typehash unchanged if `nonce` stays a `uint256` |
| M-03 | Medium | Evidence front-run reverts atomic submit-and-propose bundles | No (behavior) | `submitEvidence` returns the existing id instead of reverting on an identical digest |
| M-04 | Medium | `finalize` ignores `subject.active` | No | Extra check |
| M-05 | Medium | Hub owner can repoint modules instantly; single-step ownership | **Yes** | `transferOwnership`/`acceptOwnership` (2-step), optional timelock functions/events |
| M-06 | Medium | `IArkVerifier.verify` is not told what is being proposed | **Yes** | `verify(subjectId, proposalId, evidenceRoot)` gains `fromState`, `toState`, `subjectVersion`, `policyId` and the evidence ids |
| M-07 | Medium | Registry owner and per-policy resolver cannot be rotated; no subject policy migration | **Yes** | `ArkRegistry.transferOwnership`/`acceptOwnership`; policy successor plus subject migration function/event |
| M-08 | Medium | Events are insufficient for indexers and challengers | **Yes** | Event signatures change (see finding) |
| M-09 | Medium | One signer key under many `sourceId`s satisfies a multi-source quorum | Minor | Engine-side signer dedupe: no ABI change. Registry-side uniqueness: new error/view |
| L-01 | Low | Verifier address not validated (EOA bricks the policy; upgradeable verifier breaks immutability) | No | Validation in `registerPolicy` |
| L-02 | Low | `minEvidence > 32` accepted but unsatisfiable; `minSources` check is dead code | No / semantics | Validation; `minSources` needs a real meaning or removal (struct change if removed) |
| L-03 | Low | Verifier return-bomb: +140,612 gas measured | No | Assembly staticcall that copies 32 bytes |
| L-04 | Low | Competing proposals race; losers stay `Pending` forever | Maybe | Optional `Superseded` status |
| L-05 | Low | Engine/evidence/registry wiring is not cross-checked | No | Constructor checks |
| L-06 | Low | Consumer read API lacks liveness/active/policy context | Maybe | Richer `getState` or a separate view |
| L-07 | Low | Off-chain payload availability is unenforced and has no locator | Maybe | Optional `payloadURI`/locator in the event |
| L-08 | Low (Hypothesis) | Timestamp tolerance and finality assumptions on Monad | No | Policy minimums plus documentation |
| L-09 | Low | The source set cannot be read or enumerated on-chain | **Yes** | New views: `getSource(subjectId, sourceId)`, source count/enumeration |
| I-01..I-10 | Info | See section 5 | Some | I-04 (ERC-5267) adds a view |

---

## 2. Critical

### C-01: Free, repeatable challenges and no resolver timeout let anyone freeze any subject indefinitely
**Verified (PoC `test_C01_freeChallengeLoopAndResolverLiveness`)**
`src/ArkStateEngine.sol:162-170` (`challenge`), `:172-185` (`resolveDispute`)

**Description.**
- `challenge` is permissionless, takes no bond, and needs only a nonzero `reasonHash`.
- When the resolver rules `upheld = true`, the proposal goes back to `Pending` with a **fresh full** `challengePeriod` (`:179-180`), so it can be challenged again immediately.
- There is no limit on rounds and no deadline for the resolver to act. A `Challenged` proposal never times out.

**Exploit.** An unprivileged account watches `TransitionProposed`. It challenges each proposal one second before its deadline. Then:
- If the resolver upholds, the window restarts and the griefer repeats. The PoC runs 20 rounds.
- If the resolver rejects, the legitimate transition dies.
- If the resolver is slow or offline, the proposal stays `Challenged` forever. The PoC warps 365 days, and `finalize` still reverts with `InvalidProposal`.

The cost is gas per challenge and nothing else. One actor can block every transition on every subject. This is a total liveness failure from an unprivileged actor, so it is rated Critical even though no token or funds are at stake.

**Remediation (pick a token-free combination; "no token" is locked):**
1. **Bond in native MON.** `challenge` becomes `payable` with a policy-defined `challengeBond`. The bond is slashed to the proposer, or burned, if the challenge is dismissed, and refunded if it is upheld.
2. **One challenge per proposal.** If the resolver dismisses the challenge, the proposal goes straight to a terminal `Accepted`/`Finalizable` state instead of restarting the full window. At most, restart a short window once.
3. **Resolver timeout with a defined default.** Add `resolveDeadline = challengedAt + policy.resolutionPeriod`. Past it, anyone can call `expireDispute`. The default outcome must be documented: rejecting is the safe default for state integrity, but it hands censorship to griefers, so pair it with option 1.
4. **Optional per-policy challenger allowlist** for permissioned deployments.

**ABI:** Yes. Possibly `payable challenge`, new `ProposalStatus` members, new fields (`challengedAt`, `challenger`, `bond`), new events (`DisputeExpired`), and a `Policy` struct change (`challengeBond`, `resolutionPeriod`).

---

## 3. High

### H-01: Proposer cherry-picks evidence, so `minAgreementBps` only measures the proposer's own selection
**Verified (PoC `test_H01_cherryPickDefeatsMinAgreementBps`)**
`src/ArkStateEngine.sol:108`, `:124`, `:127-130`

**Description.** Agreement is computed as `matching / evidenceIds.length`, and the proposer chooses `evidenceIds`. A rational proposer never includes dissenting evidence, so any outcome with `minEvidence` agreeing sources passes a 100% agreement check. The README documents "quorum is calculated over the submitted evidence set", but that leaves `minAgreementBps` with no security value.

**Exploit (PoC).** The subject has 5 authorized sources and the policy is `minEvidence=2, minAgreementBps=6000`. 2 sources sign OFFLINE and 3 sign HEALTHY.
- The honest full set of 5 is **rejected** for OFFLINE.
- The 2-evidence minority set is **accepted** for OFFLINE.
- The majority can also propose HEALTHY. Both proposals are `Pending` for the same version, and whoever calls `finalize` first wins. The PoC finalizes the minority outcome.

**Remediation.**
- Measure agreement against the subject's authorized source set, not the submitted set. Either:
  - (a) require `matching * 10_000 >= activeSourceCount(subjectId) * minAgreementBps`, maintaining an active count in `ArkRegistry.configureSource`; or
  - (b) keep an on-chain "latest unexpired evidence per (subject, source)" index in `ArkEvidence`, and count the dissent from it automatically instead of trusting the proposer's list.
- Option (a) is cheaper and simpler, but it has a **liveness cost**: every offline, slow or withholding source counts as dissent, so at high `minAgreementBps` one silent source can veto every transition. That turns evidence withholding from a safety problem into a liveness one. The policy must pick its bps with that in mind (for example, agreement of a majority of *active* sources). Option (b) counts only evidence that actually exists, so silent sources do not veto, and it also helps with H-02.

**ABI:** Yes. Option (a) adds a registry view and changes the meaning of `minAgreementBps`. Option (b) adds evidence index views.

### H-02: Evidence is never consumed nor bound to the subject version; stale evidence rolls state back, and expiry is not rechecked at finalize
**Verified (PoC `test_H02_staleEvidenceRollsBackNewerState`, `test_H02b_finalizeLongAfterEvidenceExpiry`)**
`src/ArkEvidence.sol:11-12` (typehash has no version or state binding), `src/ArkStateEngine.sol:114-125` (no `observedAt` floor), `:187-206` (finalize does not recheck evidence)

**Description.**
- Evidence records can be reused in any number of proposals until `validUntil`.
- The engine never checks that evidence was observed after the subject's last transition.
- Freshness (`validUntil >= now`) is checked only at propose time. A proposal can finalize long after its evidence expired, especially after a challenge round restarts the window (C-01).

**Exploit (PoC `test_H02`).**
1. t=1000: A and B sign OFFLINE (valid until 1090). The subject transitions to OFFLINE (v1).
2. t=1030: A and B sign HEALTHY. The subject transitions to HEALTHY (v2) at t=1060.
3. t=1060: anyone re-proposes OFFLINE with the **t=1000** evidence. It finalizes at t=1095 as v3, so state is OFFLINE even though the freshest signed observation from every source is HEALTHY.

**Exploit (PoC `test_H02b`).** A proposal is challenged and the resolver upholds it 30 days later. It then finalizes about 30 days after its evidence expired.

**Remediation.** Do **not** use `state.updatedAt` as the floor. `proposeTransition` lazily calls `initializeSubject`, which sets `updatedAt = block.timestamp` (`ArkStateEngine.sol:81`, `:99`). Every piece of evidence has `observedAt <= now`, so the first proposal would always fail. Anyone could also call `initializeSubject` early to invalidate evidence already collected. Variants:
- **(A) No ABI change.**
  - Keep a **private** `mapping(bytes32 subjectId => uint64) evidenceFloor`. It is 0 at version 0. On `finalize`, set it to the maximum `observedAt` of the finalized proposal's evidence, computed at propose time and kept in a private `mapping(bytes32 proposalId => uint64)`.
  - In `proposeTransition`, require `item.observedAt > evidenceFloor[subjectId]`. Evidence older than the evidence that justified the current state can then never be used again.
  - Add a proposal-age cap in `finalize`: `block.timestamp <= proposedAt + policy.evidenceTTL + policy.challengePeriod`, or a separate policy constant. That bounds how long after expiry a proposal can still finalize, including after a C-01 dispute.
- **(B)** The same floor stored in `StateRecord`. This is visible to consumers, but the `getState` return changes, so it is an **ABI change**.
- **(C)** Recheck evidence expiry (and authorization, H-03) in `finalize`. This needs the evidence ids at finalize time: either store them in the proposal (the public `proposals` getter changes) or change `finalize(proposalId)` to `finalize(proposalId, evidenceIds)` checked against `evidenceRoot`. **ABI change.**
- **(D)** Add `uint64 subjectVersion` (or `bytes32 fromState`) to the EIP-712 `Evidence` struct, so a signature is valid only against the state it observed. **Typehash change.** Strongest, but every off-chain signer changes.

Recommended: (A) now, and decide on (D) before the ABI freeze.

### H-03: Revoking or rotating a source does not invalidate evidence it already submitted
**Verified (PoC `test_H03_revokedAndRotatedSourceEvidenceStillCounts`)**
`src/ArkStateEngine.sol:115-125` (no `isAuthorizedSource` recheck), `src/ArkRegistry.sol:120-128`

**Description.** Authorization is checked once, at `submitEvidence` (`ArkEvidence.sol:97`). After a key compromise the creator deactivates source A and rotates source B to a new signer. The compromised keys' already-submitted evidence still forms a valid quorum, which the PoC proposes and finalizes. Within one TTL window, rotation does not contain a compromise.

**Remediation.** In `proposeTransition`, require `registry.isAuthorizedSource(subjectId, item.sourceId, item.signer)` for every item. A revocation during the challenge window is only enforced if the same check also runs in `finalize`, and that needs the evidence ids (see H-02 variant C). Until then, a creator who revokes a key must also challenge any pending proposal that uses it. Also consider a per-source `epoch` incremented on every `configureSource`, recorded in the evidence record and compared at use.

**ABI:** The propose-time check needs no ABI change (optionally a new error `RevokedSource`). A finalize-time check **does** change the ABI (stored ids or a new `finalize` signature).

### H-04: `subjectId` is caller-chosen and first-come, so it can be squatted by front-running
**Verified (PoC `test_H04_subjectIdSquatting`)**
`src/ArkRegistry.sol:98-118`

**Description.** `createSubject` is permissionless and accepts any unused `subjectId`. Subjects are naturally addressed by well-known ids such as `keccak256("production-api")`. An observer copies a pending `createSubject`, lands first, becomes `creator`, and fully controls the source set, the `active` flag and, through its sources, the state. The victim's transaction reverts with `AlreadyExists`. Consumers who compute the id from a human-readable name get the attacker's subject.

**Remediation.**
- Derive the id: `subjectId = keccak256(abi.encode(msg.sender, salt))`, and return it from `createSubject`.
- Consumers must pin `(subjectId, creator)`, not just a name hash.

**ABI:** Yes (`createSubject` signature and return value; `SubjectCreated` should add `salt`).

---

## 4. Medium

### M-01: `challengePeriod = 0` and very short windows are accepted
**Verified (PoC `test_M01_zeroChallengePeriod`)**
`src/ArkRegistry.sol:79` (no bound), `src/ArkStateEngine.sol:145`, `:165`, `:190`

With `challengePeriod = 0`, `challenge` always reverts with `ChallengeWindowClosed`, and `finalize` succeeds in the same block as `proposeTransition`. Combined with H-01, H-02, H-03 and M-09, this means "first valid-looking proposal wins instantly". The test policy's 30 s window is also unrealistic for monitoring bots once you account for RPC lag and timestamp tolerance (L-08).

**Remediation:** enforce `challengePeriod >= MIN_CHALLENGE_PERIOD` (minutes, not seconds) and `evidenceTTL >= challengePeriod`. If instant policies are wanted, make them an explicit, separately named policy class.
**ABI:** No (validation only; possibly a new public constant).

### M-02: Global, strictly sequential per-signer nonce: cross-subject head-of-line blocking, re-sign race, no cancel
**Verified (PoC `test_M02_nonceHeadOfLineBlockingAcrossSubjects`, `test_M02b_sameNonceResignIsRaceable`)**
`src/ArkEvidence.sol:15`, `:96`, `:99`

**Description.**
- `nonces[signer]` is shared across every subject and source the signer serves, and evidence must land in exact nonce order.
- If one pre-signed item cannot land (in the PoC, an unrelated subject's creator deactivates their subject), every later **pre-signed** item for that signer, on every subject, is stalled. The signer can recover only by coming back online and signing a fresh item at the stuck nonce. There is no no-op cancel, so that item must be a real evidence record for some active subject. The PoC shows both the stall and this recovery. A third-party creator can therefore delay, but not permanently censor, a signer's evidence stream for other subjects.
- A signer who supersedes a signed-but-unsubmitted observation by re-signing the same nonce cannot revoke the old one. Whoever holds the old signature lands it first, and the new one reverts with `Replay`.
- There is no `invalidateNonce`.

"Forced nonce consumption" by a third party is only possible with a signature the signer actually produced. Nobody can consume a nonce without one (verified by read).

**Remediation:** use unordered nonces (a Permit2-style bitmap `nonceBitmap[signer][word]`) or per-`(signer, subjectId)` sequences, and add `invalidateNonces(...)` callable by the signer.
**ABI:** Yes (`nonces` getter signature, new function). The typehash can stay the same.

### M-03: Copying one signed evidence item from the mempool reverts atomic submit-and-propose bundles
**Verified (PoC `test_M03_evidenceFrontRunBreaksAtomicBundle`)**
`src/ArkEvidence.sol:93`, `:96`

Evidence submission is permissionless and the `evidenceId` does not depend on the submitter, so front-running gives the attacker nothing except making the original transaction revert. Any relayer or SDK contract that submits evidence and proposes in one transaction can be griefed for the price of one submission.

**Remediation:** make `submitEvidence` idempotent. If `digestUsed[digest]`, return the existing `evidenceId` (store `digest => evidenceId`) instead of reverting. Signature validity can be skipped on that path because the stored record is authoritative.
**ABI:** No (behavior change; same signature).

### M-04: `finalize` ignores `subject.active`
**Verified (PoC `test_M04_finalizeIgnoresInactiveSubject`)**
`src/ArkStateEngine.sol:187-206`

Deactivating a subject (the creator's only emergency brake) blocks new evidence and proposals, but pending proposals still finalize. A creator who deactivates after spotting a malicious proposal cannot stop it.
**Remediation:** check `registry.getSubject(subjectId).active` in `finalize` (and in `challenge`/`resolveDispute`, or document the intended behavior).
**ABI:** No.

### M-05: Hub owner can repoint every module instantly; single-step ownership transfer
**Verified (read)**
`src/ArkHub.sol:30-46`

`setModules` replaces registry, evidence and engine atomically, with no timelock, no consistency check (that `engine.registry() == registry` and `engine.evidence() == evidence`) and no partial update. Any consumer that resolves the engine through `ArkHub` at read time trusts the hub owner completely: a compromised owner points `stateEngine` at a contract that returns any state. `transferOwnership` is single-step, so a typo bricks administration. `PROTOCOL_VERSION` is a constant and is not bumped by module changes.

**Remediation:**
- Use 2-step ownership (`transferOwnership` + `acceptOwnership`) and a timelocked `setModules` (queue, then execute after a delay, with events).
- Cross-check the module wiring on set.
- Document that consumers should **pin** module addresses and treat a hub change as an upgrade event.

**ABI:** Yes.

### M-06: The external verifier is not told what is being proposed
**Verified (read)**
`src/interfaces/IArkVerifier.sol:5-9`, `src/ArkStateEngine.sol:138-143`

`verify(subjectId, proposalId, evidenceRoot)` does not pass `fromState`, `toState`, `subjectVersion`, `policyId` or the evidence ids. `evidenceRoot` is a hash of the ids and `proposalId` is a hash, so the verifier can only recover `toState` by brute-forcing the schema's states against the `proposalId` preimage (theoretically possible, but impractical). The proposal is also not yet in storage when `verify` is called. A verifier therefore cannot meaningfully check that the evidence supports *this* transition.

**Remediation:** use `verify(bytes32 subjectId, bytes32 proposalId, bytes32 fromState, bytes32 toState, uint64 subjectVersion, bytes32 policyId, bytes32[] calldata evidenceIds)`, or pass a struct.
**ABI:** Yes (interface).

### M-07: Registry owner and per-policy resolver cannot be rotated; no policy migration for subjects
**Verified (read)**
`src/ArkRegistry.sol:19`, `:36-39` (no ownership transfer), `:83-94` (resolver fixed in an immutable policy), `:98-118` (`policyId` fixed per subject)

- Losing or compromising the registry owner key is permanent. No new schemas or policies can be registered, and a compromised key can register malicious policies forever. Existing policies cannot be changed, which is correct for immutability.
- A compromised or lost resolver key affects every subject on that policy forever, because subjects cannot migrate. The README acknowledges that migration is missing.
- Subject `creator` is also non-transferable.

**Remediation:**
- Add 2-step ownership on `ArkRegistry`.
- Add `migrateSubjectPolicy(subjectId, newPolicyId)` restricted to the creator, constrained to the same schema, delayed so it cannot race pending proposals, and invalidating pending proposals by bumping a `policyEpoch`.
- Add a creator transfer.
- Keep `Policy` immutable; the "versioning" happens by creating a new `policyId` with a `predecessor` link.

**ABI:** Yes.

### M-08: Events are insufficient for indexers, challengers and consumers
**Verified (read)**
`src/ArkStateEngine.sol:41-57`, `src/ArkEvidence.sol:19-26`, `src/ArkRegistry.sol:130-135`

- `TransitionProposed` lacks the `proposer`, `policyId`, `subjectVersion` and **evidence ids**. Only `evidenceRoot` is stored, so a challenger must reconstruct the ids from transaction calldata. That fails when the call goes through a contract, a multicall or an account-abstraction wallet.
- `EvidenceSubmitted` lacks `observedAt`, `validUntil`, `nonce` and the submitter.
- `setSubjectActive` emits no event at all.
- `DisputeResolved` lacks the resolver and the new deadline. Its `upheld` flag is ambiguous: it means "the proposal is upheld / the challenge is dismissed".
- `TransitionChallenged` does not emit the deadline that was reset.
- No event on `ArkRegistry` ownership (it has none).

**Remediation:** add these fields to the events. Emit `bytes32[] evidenceIds` in `TransitionProposed` (about 32×32 bytes at most), or store them. Add `SubjectActiveSet(subjectId, active)`. Rename `upheld` to `proposalUpheld` or use an enum outcome.
**ABI:** Yes (event signatures and topics).

### M-09: One signer key registered under several `sourceId`s satisfies a multi-source quorum alone
**Verified (PoC `test_M09_oneSignerManySourceIds`)**
`src/ArkRegistry.sol:120-127` (no signer uniqueness), `src/ArkStateEngine.sol:119-121` (dedupes `sourceId`, not `signer`)

*Severity rationale.* This needs the subject creator to register one key twice, and the creator is already fully trusted for its subject: a malicious creator could just as easily generate two keys. It is rated Medium, not High, because the real risk is **misconfiguration and consumer deception**. An operator reusing one monitoring key across "independent" source ids, or a consumer auditing `SourceConfigured` events, sees N sources where there is one key. The protocol can rule this out cheaply.

**Description.** Source independence is enforced only by `sourceId` uniqueness inside a proposal. The registry lets the same `signer` back any number of `sourceId`s. The PoC configures `SOURCE_C` with signer A's key and reaches a `minSources = 2` quorum with one key.

**Limits.** Deduping signers stops one *key* posing as many sources. It cannot stop one *operator* running many keys (a Sybil). On-chain, independence is only as strong as the subject creator's honesty about who controls each key (see the threat model, "creator is trusted for its subject").

**Remediation.**
- Engine: reject duplicate `item.signer` in the inner loop (`:119-121`).
- Registry: maintain `signerSource[subjectId][signer]` and reject a signer already bound to another active `sourceId`.
- Document that `minSources` counts creator-declared identities, not independent operators.

**ABI:** Engine fix: none. Registry fix: optional new error/view.

---

## 5. Low

### L-01: Verifier address is not validated; an EOA verifier bricks the policy, and an upgradeable verifier breaks immutability
**Verified (PoC `test_L01_eoaVerifierBricksPolicy`) / Verified (read) for upgradeability**
`src/ArkRegistry.sol:66-96`, `src/ArkStateEngine.sol:138-143`

A staticcall to an address without code succeeds with empty returndata, so `result.length < 32` reverts every proposal. Because policies are immutable, the policy is dead. Separately, nothing prevents a proxy or upgradeable verifier, whose logic can change after registration, which undermines "immutable policy".
**Remediation:** require `verifier.code.length > 0`. Keep an owner-managed verifier allowlist with the `extcodehash` recorded in the policy and checked at call time.
**ABI:** No. Recording `verifierCodeHash` in `Policy` would be a struct change.

### L-02: `minEvidence > 32` is accepted but unsatisfiable; the `minSources` check is unreachable
**Verified (PoC `test_L02_unsatisfiablePolicyAccepted`, read)**
`src/ArkRegistry.sol:78`, `src/ArkStateEngine.sol:108`, `:127-130`

- `proposeTransition` caps the evidence set at 32, but `registerPolicy` accepts `minEvidence` up to 65535.
- `matching >= minEvidence >= minSources` always holds after `:127`, so `:130` can never revert. Because `sourceId`s are unique per set, `minSources` adds nothing beyond `minEvidence`.

**Remediation:** require `minEvidence <= 32`. Either give `minSources` its own meaning (distinct *signers* or operators, see M-09) or drop it.
**ABI:** None for the validation. Dropping the field changes the `Policy` struct.

### L-03: Verifier return-bomb
**Verified (PoC `test_L03_verifierReturnBombGasCost`; Slither `return-bomb`)**
`src/ArkStateEngine.sol:139-142`

The engine copies all returndata into memory. A verifier that returns `true` followed by about 160 KB raised `proposeTransition` gas from **337,572 to 478,184 (+140,612)** in the PoC. The bomb is bounded: the verifier pays for its own memory expansion inside the 150k cap, so the returndata it can produce (and the engine's copy cost) is capped at about the size measured here. The verifier is chosen by the registry owner, so the impact is griefing proposers, not a bypass.
**Remediation:** use an assembly `staticcall`, require `returndatasize() == 32`, and copy only 32 bytes.
**ABI:** No.

### L-04: Competing proposals race to `finalize`; losers stay `Pending` forever
**Verified (PoC, part of `test_H01_cherryPickDefeatsMinAgreementBps`)**
`src/ArkStateEngine.sol:133-136`, `:187-195`

Any number of proposals can exist for one `subjectVersion`. The first to be finalized wins, the rest revert with `StaleSubjectVersion` but keep status `Pending` indefinitely, and `proposals(...)` keeps reporting them as `Pending`. This confuses UIs and indexers and turns finalize into a race.
**Remediation:** compute an effective status in a view (`Superseded` when `subjectVersion != state.version`), or allow only one open proposal per subject version.
**ABI:** Maybe (enum member or view).

### L-05: Module wiring is not cross-checked
**Verified (read)**
`src/ArkStateEngine.sol:70-74`, `src/ArkEvidence.sol:33-36`

`ArkStateEngine` does not check `IArkEvidence(evidence_).registry() == registry_`. A mis-wired deployment validates evidence against one registry and policies against another.
**Remediation:** check it in the constructor (this needs `registry()` on `IArkEvidence`) and in the deployment script.
**ABI:** Minor (interface addition).

### L-06: Consumer read API lacks the context needed for safe reads
**Verified (read)**
`src/ArkStateEngine.sol:85-92`

- `getState` returns the schema's initial state with `version = 0, initialized = false` for any existing subject, including inactive ones. It does not expose `active`, `policyId`, the creator, or whether a proposal is pending.
- State never goes stale on-chain: an OFFLINE recorded months ago reads the same as one recorded a second ago.

See the consumer checklist in `docs/threat-model.md`.
**Remediation:** add a `getStateView` that returns `(state, subjectActive, policyId, pendingProposalCount or latestProposalId)`. Document a mandatory `updatedAt` freshness check for consumers.
**ABI:** Maybe (new view).

### L-07: Off-chain payload availability is unenforced and has no locator
**Verified (read)**
`src/ArkEvidence.sol:70-115`

Only `evidenceHash` is committed. There is no URI, content-addressed locator or availability attestation. A signer or proposer can withhold the raw payload, and a challenger cannot then show the evidence is wrong or even what it says.
**Remediation:** emit a `payloadLocator` (for example a CID multihash) alongside `evidenceHash`, and specify in the off-chain spec that `evidenceHash = keccak256(canonical payload bytes)`. Treat "payload unavailable within X" as a valid challenge reason with a defined resolver procedure.
**ABI:** Maybe (event field).

### L-08: Timestamp tolerance and finality on Monad
**Hypothesis (not verified against Monad documentation in this pass)**
`src/ArkEvidence.sol:85-86`, `src/ArkStateEngine.sol:116`, `:145`, `:165`, `:190`

All windows use `block.timestamp` with one-second resolution and exact boundaries.
- `challenge` is allowed while `now < deadline`; `finalize` while `now >= deadline`. There is no overlap, which was verified by read.
- We have not verified Monad's bounds on proposer timestamp drift or its monotonicity guarantees. Policy windows should be orders of magnitude larger than any plausible drift (minutes, not seconds).
- Off-chain components (relayers, challengers, indexers) should act only on blocks in Monad's finalized state, never on speculative or proposed state from RPC. Confirm Monad's exact block-state terminology and finality latency before the testnet runbook.
- On-chain consumers on the same chain share the engine's ordering, so reorgs do not create an intra-chain inconsistency.

**Remediation:** policy minimums (M-01) and documentation. No code change.


### L-09: The source set cannot be read or enumerated on-chain
**Verified (read)**
`src/ArkRegistry.sol:24` (`sources` is `private`), `:154-157`

The only view is `isAuthorizedSource(subjectId, sourceId, signer)`, which requires knowing the signer in advance. There is no `getSource`, no count and no enumeration. Consumers, challengers and policy reviewers must rebuild the source set from `SourceConfigured` events through an indexer (TB5 in the threat model) to judge source independence (M-09), the H-01 denominator or a revocation (H-03).
**Remediation:** add `getSource(subjectId, sourceId) returns (address signer, bool active)` and an active-source count (needed anyway for H-01 option a). Optionally add an enumerable source-id list per subject, capped.
**ABI:** Yes (new views).
---

## 6. Informational

- **I-01: Verifier gas starvation (63/64) fails closed today. Verified (PoC `test_I01_verifierGasStarvationFailsClosed`).**
  - `staticcall{gas: 150_000}` gets less gas when the caller passes less.
  - The PoC uses a deliberately unsafe verifier that returns `true` when its inner check runs out of gas. It sanity-checks that the verifier fails open at 60k and rejects at 150k.
  - It then sweeps the outer gas from 60,000 to 1,500,000 in 2,500 steps: **0 successful proposals**. When the verifier is starved, the 1/64 left to the engine cannot pay for the proposal's storage writes.
  - **Scope of the claim:** this holds for verifiers that *burn* their forwarded gas before failing open, which is what the PoC models (the inner call runs out of gas). The engine also gets back whatever gas the verifier did not use. A verifier that fails open *cheaply* (for example `if (gasleft() < X) return true;`) would return most of its budget, and the engine could then pay for the writes. That case is a **hypothesis**: not tested, and plausibly exploitable.
  - This safety is incidental: it holds only while there are many SSTOREs after the call. **Recommendation:** add `if (gasleft() < 150_000 * 64 / 63 + buffer) revert` before the call so verifier behavior is gas-independent by construction.
- **I-02: Signature malleability is handled. Verified (PoC `test_I02_vNormalisationNoReplay`).** Low-`s` is enforced (`ArkEvidence.sol:131`). `v ∈ {0,1}` is normalized to `{27,28}` (`:134`), so two byte encodings recover the same signer. Replay is still blocked because `evidenceId = keccak256(digest, signer)` does not depend on the signature bytes and the digest/nonce is consumed.
- **I-03: EIP-712 digest matches the standard. Verified (PoC `test_I03_eip712DigestMatchesStandard`)** against Foundry's independent `eip712HashTypedData`. The domain separator is recomputed with live `block.chainid` (fork-safe) and `address(this)`, so cross-chain and cross-deployment replay is prevented. `subjectId` and `sourceId` are in the struct, so cross-subject and cross-source replay is prevented (verified by read).
- **I-04: No ERC-5267 `eip712Domain()`.** Wallets and SDKs must hard-code the domain. Adding it is an ABI addition.
- **I-05: `digestUsed` is redundant with strict sequential nonces.** It costs about 20k gas per submission. It becomes necessary if nonces become unordered (M-02), so keep it in mind when redesigning.
- **I-06: `ArkStateEngine` does not inherit `IArkStateEngine`.** The interface omits `proposeTransition`, `challenge`, `resolveDispute` and `proposals`. Its tuple `getState` is ABI-compatible with the struct return (all static fields), verified by read. Slither `missing-inheritance`.
- **I-07: Versioning is cosmetic.** `Schema.version` and `Policy.version` are hard-coded to `1` (`ArkRegistry.sol:62`, `:92`). Immutability is real (there are no setters), but there is no successor link.
- **I-08: Schema has no transition graph.** Any valid state can move to any other valid state. If some transitions must be forbidden, that needs an allowed-transition map.
- **I-09: Evidence outcomes are not validated against the schema** (`ArkEvidence.sol:81`). Such evidence is harmless because it can never match a valid `toState`, but it wastes storage. `createSubject(0, ...)` reverts with `AlreadyExists` instead of `InvalidInput` (`ArkRegistry.sol:104`).
- **I-10: Monad parallel execution.** There are no correctness assumptions about parallelism (verified by read). `nonces[signer]` and `subjectProposalNonce[subjectId]` are hot slots that serialize per signer and per subject, which is expected.

### Slither triage (`security/tools/slither.txt`, 15 results)
| Detector | Location | Triage |
|---|---|---|
| uninitialized-local (×2) | `ArkRegistry.sol:54`, `ArkStateEngine.sol:110` | False positive (zero default is intended) |
| calls-loop | `ArkStateEngine.sol:115` | Accepted: the loop is bounded to 32 view calls on a trusted module |
| return-bomb | `ArkStateEngine.sol:139-141` | **True positive**, see L-03 |
| timestamp (×5) | evidence/engine windows | Accepted by design; see L-08 and M-01 |
| assembly | `ArkEvidence.sol:126-130` | Reviewed: correct calldata reads, length checked first |
| cyclomatic-complexity | `proposeTransition` | Info; splitting it helps once the H-01..H-03 and M-09 checks are added |
| low-level-calls | `ArkStateEngine.sol:139` | Intended; see L-01, L-03, I-01 |
| missing-inheritance | `ArkStateEngine` | I-06 |
| naming-convention | `IArkHub.PROTOCOL_VERSION` | Ignore |
| immutable-states | `ArkRegistry.owner` | Do **not** make it immutable; the owner needs rotation (M-07) |

Aderyn could not be run (`security/tools/aderyn.txt`).

---

## 7. Cross-cutting conclusions

1. **Cryptographic validity is not truth.** Every check in `ArkEvidence` proves only that an authorized key signed a payload hash. Today the safety of a finalized state rests entirely on: (a) the subject creator's honesty about source independence, (b) at least one honest, funded and online challenger watching each subject, and (c) an honest, live resolver. C-01 breaks (b) and (c) for liveness. H-01 to H-03 and M-09 widen the set of attacks that (b) must catch.
2. **Collusion thresholds.** Because of H-01, the effective threshold is **`minEvidence` colluding (or compromised) source keys in absolute terms**, not any fraction of the source set. `minAgreementBps` and `minSources` add nothing against a coordinated minority (L-02). `registerPolicy` accepts `minEvidence = 1`, which makes a single key sufficient. Beyond source keys:
   - the subject creator alone can push any outcome (it controls the source set);
   - any one challenger plus the resolver can censor any proposal;
   - the resolver alone can stall every challenged proposal (C-01);
   - the registry owner alone can create policies whose resolver or verifier it controls, but subjects must opt in.
3. **Who can push a false state today?** Without privileges, any proposer can push a minority, stale or revoked-key outcome (H-01, H-02, H-03) if no one challenges within `challengePeriod`. The subject creator can push any outcome by configuring sources it controls (by design: document it). The resolver cannot push a state, but together with any challenger it can censor any proposal.
4. **Fixes before freezing the ABI:** C-01, H-01, H-02 (if variant B, C or D), H-03 (finalize-time part), H-04, M-02, M-05, M-06, M-07, M-08 and L-09 all change external signatures, events, views or the typehash. H-02 variant A, H-03 (propose-time part), M-09 (engine side), M-01, M-03, M-04, L-01 to L-03 and L-05 are internal.
