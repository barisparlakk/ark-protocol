# ARK Protocol ABI v1 candidate: Security Review, Pass 2

Commit reviewed: `4dba7fb` ("Merge core hardening (ABI v1 candidate)"), branch `integration/abi-v1`.
Scope: `src/**`, `test/core/**`, `docs/interfaces.md`, and the pass-1 findings in `security/review-pass1.md`.
Line references are to `4dba7fb`. Method: manual read, Foundry PoCs (`security/poc/`), and Slither 0.11.6 (`security/tools/slither-pass2.txt`).

Each finding is labeled **Verified (PoC)**, **Verified (read)** or **Hypothesis**. This is not an audit. See `security/README.md`.

PoC suites (run with `FOUNDRY_TEST=security/poc forge test -vvv`):
- `security/poc/ArkPass2Regression.t.sol` (34 tests as of round 2, `eb7eb72`) replays each fixed pass-1 and pass-2 attack on v1 and expects it to fail. A failure there means a fix regressed.
- `security/poc/ArkPass2Findings.t.sol` (4 tests as of round 2, `eb7eb72`: N-04, N-05, N-07, N-08, accepted as is) holds PoCs for items left open by design. Each one **passes while the behavior is present**.
- `security/poc/ArkPass3Findings.t.sol` (6 tests as of pass 3) holds PoCs for new/residual findings from `security/review-pass3.md`.

> **Round-2 status update (`eb7eb72`, commits `5490c63..ee398a8`):** Core hardening round 2 landed B1–B3 and S0–S5, fixing **N-01, N-02, N-03, N-06, N-09, H-02b, H-03, M-01, M-02, and M-03**. Each fix is covered by a regression test in `security/poc/ArkPass2Regression.t.sol` (cited below). Pass-3 review of round 2 and remaining/residual findings (P3-01 to P3-05) live in `security/review-pass3.md`.

---

## 0. Summary

The hardening pass closed every attack path that pass 1 demonstrated with a PoC:
- free challenge loops (C-01);
- cherry-picked evidence by omission (H-01);
- stale-evidence rollback (H-02);
- propose-time use of revoked keys (H-03);
- subject squatting (H-04).

A regression test proves each one. C-01, H-02 and H-04 are fully fixed. H-01, H-02b and H-03 are only partially fixed: the remaining parts are the timing lever (N-01) and the absence of any evidence check at finalize. Most medium and low findings are fixed as well.

What remains comes from the new aggregation design itself. The engine takes **one snapshot at propose time** and never looks at the evidence again:
- **N-01 (High).** The agreement denominator is "fresh evidence right now", and every finalized transition resets it to zero. A colluding minority that reports first after a transition, or while honest evidence has lapsed, gets a proposal through that the full source set would reject a second later.
- **N-02 (Medium).** Finalize does not re-check the evidence. A proposal whose sources have since flipped still finalizes, and because the floor is the finalize time, that also erases the newer, contrary evidence.

Defense against both rests entirely on the gated challenge plus a live resolver, and that path has its own gaps (N-03 to N-06).

**ABI freeze recommendation (section 5): freeze after three breaking changes.**
1. A `minParticipationBps` policy field.
2. Drop the global sequential nonce check. The typehash is unchanged.
3. Split `resolveChallenge(bool)` into two functions.

The most important fix is a re-check of the evidence in `finalize`. It needs no signature change and can land after the freeze, but its behaviour, including whether `finalize` re-calls the verifier, should be decided before testnet.

---

## 1. Pass-1 findings: status on `4dba7fb`

Status: **Fixed**, **Partially fixed**, **Open**, or **Obsolete** (the code path no longer exists). "Proof" names the passing test. Pass-2 regression tests are in `ArkPass2Regression.t.sol`, open-issue PoCs in `ArkPass2Findings.t.sol`, and the rest are Worker A's tests under `test/core/`. Every named test was run on this commit; output is in the report.

| ID | Status | Evidence (`4dba7fb`) | Proof |
|---|---|---|---|
| C-01 free repeatable challenges, no resolver timeout | **Fixed** (residual risk: N-03, N-04, N-06) | One challenge: `ArkStateEngine.sol:140`. Stakeholder gating: `:146-149`. Dismissal goes to Pending, finalizable at once, no new window: `:172-177`. Resolver deadline: `:166-168`. Timeout expiry: `:228-232` | `test_C01_challengeIsGatedSingleAndTimeBounded`; A: `test_challenge_onlyOncePerProposal`, `test_challenge_authorizedChallengers`, `test_resolverTimeout_boundaries`, `test_resolve_challengeDismissedFinalizesImmediately` |
| H-01 proposer cherry-picks evidence | **Partially fixed** | Omission is impossible: the engine reads the latest evidence of every active source (`:267-310`). Choosing *when* to propose is still a lever: see **N-01** | `test_H01_minorityCannotOmitDissent`; A: `test_cherryPicking_dissentCannotBeOmitted`. Open part: `test_N01_minorityWinsTheSnapshotAfterATransition` |
| H-02 stale evidence rolls state back | **Fixed** | Only the latest evidence per source is reachable (`ArkEvidence.sol:136`, `ArkStateEngine.sol:286`). Floor is `observedAt > lastTransitionAt` (`:288`). The floor cannot be moved early: `initializeSubject` leaves `lastTransitionAt = 0` | `test_H02_staleEvidenceCannotRollBackState`; A: `test_staleEvidence_beforeLastTransitionIgnored`, `test_staleEvidence_sameTimestampBoundary` |
| H-02b expiry not rechecked at finalize | **Fixed in round 2 (`eb7eb72`)** (was Partially fixed on `4dba7fb`) | Round 2 (S0) re-aggregates evidence in `finalize`, so lapsed evidence no longer counts after an unchallenged window or a dismissed challenge | `test_H02b_unchallengedFinalizeWindowIsBounded`, `test_H02b_dismissalCannotFinalizeOnExpiredEvidence`; A: `test_finalize_expiryBoundaries`, `test_finalize_rechecksEvidenceValidity` |
| H-03 revoked/rotated source evidence counts | **Fixed in round 2 (`eb7eb72`)** (was Partially fixed on `4dba7fb`) | Propose-time checks (`4dba7fb`) plus round-2 finalize re-check (S0): revoking or rotating a source after proposal creation stops finalization | `test_H03_revokedOrRotatedEvidenceNotCountedAtPropose`, `test_H03_activeSinceBoundaryIsExclusive`, `test_H03_revocationAfterProposalStopsFinalize`; A: `test_deactivatedSource_evidenceNotCounted`, `test_rotatedSigner_evidenceNotCounted`, `test_finalize_rechecksSourceAuthorization` |
| H-04 subjectId squatting | **Fixed** | `subjectId = keccak256(chainid, registry, creator, salt)` (`ArkRegistry.sol:149`, `:226-228`) | `test_H04_subjectIdCannotBeSquatted`; A: `test_createSubject_cannotBeSquatted` |
| M-01 zero / very short challenge period | **Fixed in round 2 (`eb7eb72`)** (was Partially fixed on `4dba7fb`; residual `resolutionTimeout = 1` tracked in pass 3 as P3-03) | Round 2 (S3) enforces `challengePeriod >= 60` and `evidenceTTL >= challengePeriod` (`ArkRegistry.sol:139-143`) | `test_M01_zeroChallengePeriodRejected`, `test_M01_shortOrInvertedWindowsRejected`; A: `test_registerPolicy_validation` |
| M-02 global sequential nonce | **Fixed in round 2 (`eb7eb72`)** (was Open on `4dba7fb`) | Round 2 (B2) removed `nonces` and `InvalidNonce`; `nonce` is now a signer-chosen `uint64` (`NonceOutOfRange` above `type(uint64).max`), so an unlandable item no longer stalls later items | `test_M02_unlandableItemDoesNotStallOtherSubjects`, `test_M02_expiredItemDoesNotStallLaterItems`; A: `test_nonce_unorderedAndBounded`, `test_unlandableItemDoesNotStallLaterItems` |
| M-03 front-run reverts atomic bundles | **Fixed in round 2 (`eb7eb72`)** (was Open on `4dba7fb`; boundary caveat P3-04) | Round 2 (S4) returns the existing `evidenceId` with no state change or event when `_records[evidenceId].exists` (`ArkEvidence.sol:116`) | `test_M03_duplicateRelayIsIdempotent`; A: `test_replay_landedSignatureIsNoOp`, `test_replay_supersededSignatureCannotRollBack` |
| M-04 finalize ignores `subject.active` | **Fixed** | `ArkStateEngine.sol:195`. Note: reactivation revives pending proposals (Info N-12) | `test_M04_finalizeRequiresActiveSubject`; A: `test_inactiveSubject_blocksProposeAndFinalize` |
| M-05 hub owner instant repoint, single-step owner | **Partially fixed** | Two-step ownership (`ArkHub.sol:46-56`). No timelock, and no wiring cross-check in `setModules` (`:31-41`). Mitigated by the documented "pin module addresses" rule | A: `test_ownership_twoStep` (ArkHubTest), `test_setModules` |
| M-06 verifier not told what is proposed | **Fixed** | `verify(proposalId, subjectId, fromState, toState, evidenceIds)` (`IArkVerifier.sol:9-15`). `policyId` and `subjectVersion` are not passed but the verifier can read them during the staticcall: `registry.getSubject().policyId`, and `engine.getState().version` is already initialized and unchanged | `test_M06_verifierSeesTargetState`; A: `test_verifier_receivesEvidenceSet` |
| M-07 owner/resolver not rotatable, no migration | **Partially fixed** | Registry two-step owner (`ArkRegistry.sol:51-61`). Resolver rotation through a policy successor plus `migrateSubjectPolicy` (`:176-187`). The subject creator is still non-transferable | `test_M07_ownerAndResolverRotate`; A: `test_policyLineage`, `test_migrateSubjectPolicy` |
| M-08 events insufficient | **Fixed** | `TransitionProposed` carries proposer, policyId, version and evidenceIds. `EvidenceSubmitted` carries observedAt, validUntil and nonce. `SubjectActiveSet`, `ChallengeResolved(resolver, deadlines)`, `TransitionChallenged(resolveBy)` and registry ownership events all exist (`IArkStateEngine.sol:67-110`, `IArkEvidence.sol:26-36`, `IArkRegistry.sol:89-117`) | A: `test_lifecycle_proposeAndFinalize` (`TransitionProposed`), `test_challenge_emitsAndBlocksFinalize` (`TransitionChallenged`), `test_configureSource_storesAndEmits` (`SourceConfigured`), `test_setSubjectActive_emits` (`SubjectActiveSet`), all with `expectEmit` |
| M-09 one key, many sourceIds | **Fixed** | Registry signer binding (`ArkRegistry.sol:211-215`), engine dedupe (`ArkStateEngine.sol:292-299`) | `test_M09_signerBoundToOneActiveSource`; A: `test_configureSource_sameSignerTwoSourcesRejected` |
| L-01 verifier not validated / upgradeable | **Partially fixed** | No-code verifier rejected at registration (`ArkRegistry.sol:139`) and at call time (`ArkStateEngine.sol:337`). Upgradeability remains a registry-owner trust issue. A stored `extcodehash` would **not** help: a proxy's code hash stays the same across upgrades. Accept and document | `test_L01_eoaVerifierRejected` |
| L-02 unsatisfiable policy, dead `minSources` | **Fixed** | `1 <= minAgreeing <= minParticipants <= 16` (`ArkRegistry.sol:131-132`). `minSources` is gone; all three checks at `ArkStateEngine.sol:78-84` are reachable | `test_L02_unsatisfiablePolicyRejected`; A: `test_registerPolicy_validation` |
| L-03 verifier return bomb | **Fixed** | Assembly staticcall copies 32 bytes; `returndatasize == 32` is required (`:345-351`). Measured: a 160 KB bomb costs +63,560 gas over a 32-byte `false`, and all of that is the verifier's own memory expansion inside its 150k budget (pass 1: +140,612) | `test_L03_returnBombCostBounded`; A: `test_verifier_returnBomb` |
| L-04 losing proposals stay Pending | **Fixed** | `expireProposal` with `ExpiryReason.Superseded` (`:213-237`) | `test_L04_supersededProposalClosesOut`; A: `test_concurrentProposals_staleNeverFinalizes` |
| L-05 module wiring unchecked | **Fixed** (engine) | `ArkStateEngine.sol:43`. The hub still does not cross-check (see M-05) | `test_L05_engineRejectsMiswiredModules`; A: `test_constructor_validatesModules` |
| L-06 consumer read API lacks context | **Fixed in round 2 (`eb7eb72`)** (example consumer updated) | `StateRecord` has `initialized`, `lastTransitionAt` and `lastTransitionId`; `active` and `policyId` are read from `ArkRegistry`. Round 2 (`df3572d`) updated `test/mocks/ArkStateConsumer.sol` to enforce `active`, pinned `policyId`, and `maxAge` freshness per the threat-model checklist | A: `test_consumerSeesStateOnlyAfterFinalization`, `ArkStateConsumerTest` |
| L-07 payload availability, no locator | **Open** (accept) | Only `evidenceHash` is committed. Recommendation: keep the ABI and specify off-chain that `evidenceHash` is the content hash and the locator is derived from it | none |
| L-08 Monad timestamps / finality | **Open** (Hypothesis) | All windows are one-second `block.timestamp` comparisons. See N-14 | none |
| L-09 source set not enumerable | **Fixed** | `getSource`, `getSubjectSources` and `sourceOfSigner` (`ArkRegistry.sol:260-280`) | `test_L09_sourceSetReadable` |
| I-01 verifier gas starvation | **Fixed** | `gasleft() >= 150_000*64/63 + 10_000` before the call (`:338-340`). The pass-1 *cheap fail-open* hypothesis was tested and does not hold on v1: across 321 gas limits (100k to 900k), 0 approvals, 65 `InsufficientGasForVerifier`, 227 `VerifierRejected`, and the remaining 29 reverted otherwise (out of gas; not classified further) | `test_I01_cheapFailOpenVerifierCannotBeStarved`; A: `test_verifier_starvationFailsClosed`, `test_verifier_insufficientGasError` |
| I-02 `v` normalization | **Fixed** (stricter) | Only `v ∈ {27, 28}` and low-s are accepted (`ArkEvidence.sol:184-185`) | `test_I02_nonCanonicalVRejected`; A: `test_signature_badVRejected` |
| I-03 EIP-712 digest | **Fixed** (still holds) | Matches Foundry's independent `eip712HashTypedData` | `test_I03_eip712DigestMatchesStandard`; A: `test_eip712_independentDigestAccepted` |
| I-04 no ERC-5267 | **Fixed** | `eip712Domain()` (`ArkEvidence.sol:53-67`) | A: `test_eip712_domainMatchesSpec` |
| I-05 redundant `digestUsed` | **Obsolete** | Removed. `evidenceId` existence is kept as an unreachable guard (`:122`) | (read) |
| I-06 engine does not inherit interface | **Fixed** | All modules inherit their interfaces | (read; compiles) |
| I-07 cosmetic versioning | **Fixed** | Policy `familyId`/`version`/successor chain (`ArkRegistry.sol:98-109`) | A: `test_policyLineage` |
| I-08 no transition graph | **Open** (product decision) | Any schema state can still move to any other. Adding a graph later changes `registerSchema` | none |
| I-09 outcome not validated | **Fixed** | `ArkEvidence.sol:104` | `test_I09_outcomeMustBeSchemaState`; A: `test_outcomeMustBeSchemaState` |
| I-10 Monad parallel execution | **Updated in round 2 (`eb7eb72`)** (Info) | No parallelism assumptions. With `nonces` removed (B2), no hot-path slot is shared across subjects: `_states[subject]` and `latestEvidenceId[subject][source]` are per-subject | (read) |

Pass-1 PoC file `security/poc/ArkPass1PoC.t.sol` was removed in pass 2 because it targets the `3cf767b` ABI and no longer compiles. It is still in git history (`git show 4dba7fb:ark-protocol/security/poc/ArkPass1PoC.t.sol`). Its 18 PoCs map as follows (updated for round 2, `eb7eb72`):

| Pass-1 PoC | Fate |
|---|---|
| `test_C01_*`, `test_H01_*`, `test_H02_*`, `test_H02b_*`, `test_H03_*`, `test_H04_*`, `test_M01_*`, `test_M04_*`, `test_M09_*`, `test_L01_*`, `test_L02_*`, `test_L03_*`, `test_I01_*`, `test_I02_*`, `test_I03_*` | All ported to `ArkPass2Regression.t.sol` as expect-fail regression tests (H-02b, H-03 and M-01 open parts moved from `ArkPass2Findings.t.sol` to `ArkPass2Regression.t.sol` in round 2) |
| `test_M02_nonceHeadOfLineBlockingAcrossSubjects` | Fixed in round 2 (B2); moved to `ArkPass2Regression.t.sol` (`test_M02_unlandableItemDoesNotStallOtherSubjects`, `test_M02_expiredItemDoesNotStallLaterItems`) |
| `test_M02b_sameNonceResignIsRaceable` | **Obsolete as written.** Folded into M-02 (fixed in round 2) |
| `test_M03_evidenceFrontRunBreaksAtomicBundle` | Fixed in round 2 (S4); moved to `ArkPass2Regression.t.sol` (`test_M03_duplicateRelayIsIdempotent`) |

---

## 2. New findings on the v1 design

Ranked by severity. Each one names its PoC in `ArkPass2Findings.t.sol`.

### N-01 (High): The agreement denominator is "fresh evidence at propose time", and every transition resets it, so a timed minority can pass a proposal
**Fixed in round 2 (`eb7eb72`)** — regression tests: `test_N01_laterDissentBlocksTheSnapshotAtFinalize`, `test_N01_participationShareRejectsTheSnapshot` in `ArkPass2Regression.t.sol` (originally verified on `4dba7fb` by `test_N01_minorityWinsTheSnapshotAfterATransition`). Residual finalize-timing / dormant-proposal bypass tracked in `security/review-pass3.md` as **P3-01**.
`ArkStateEngine.sol:74-84` (snapshot), `:288` (floor), `:203` (floor = finalize time)

**Description.**
- Participants are the active sources whose latest evidence is fresh *at the moment of proposing* (`:288-290`). The proposer cannot drop dissent, but it chooses **when** to take the snapshot.
- Three things shrink the denominator:
  - every `finalize` sets `lastTransitionAt = now`, which excludes all evidence observed up to then;
  - honest evidence lapses at `validUntil`;
  - a source's `activeSince` is reset on reconfiguration.
- Dissent that arrives after the proposal is never counted. Only a challenge can stop the proposal.
- With `k` colluding keys, the worst case for the honest side is a snapshot holding the fewest honest participants allowed: `max(0, minParticipants - k)`. The proposal passes iff `k >= minAgreeing` and `k * 10_000 >= max(k, minParticipants) * minAgreementBps`. That is set by the **absolute** `minParticipants`, not by the size of the source set. A policy is shared across subjects with different source counts, so it cannot express "a majority of this subject's sources".

**Exploit (PoC).** 5 sources, policy `(minParticipants 3, minAgreeing 2, 6000 bps)`.
1. All five report HEALTHY, and the subject finalizes HEALTHY.
2. In the next second, colluding A and B report OFFLINE and honest C reports HEALTHY. The proposal OFFLINE passes at 2/3 = 6666 bps.
3. One second later D and E report HEALTHY. A fresh OFFLINE proposal now fails with `InsufficientAgreement(2, 5, 6000)`.
4. The snapshot proposal still finalizes OFFLINE at its deadline.

2 of 5 keys decided the state. This was the liveness trade-off flagged for pass-1 option (b): silent sources do not veto. The PoC shows it is also a safety lever whenever the honest sources are momentarily not fresh, and they are guaranteed not to be fresh right after each transition.

**Remediation.**
1. **Re-aggregate at finalize** (no signature change). In `finalize`, re-run `_collectEvidence(subjectId, toState, state.lastTransitionAt, policy.evidenceTTL)` and require the same three thresholds over the *current* snapshot. Dissent reported during the challenge window then blocks the proposal automatically, without a challenge or a resolver. This also fixes N-02, H-02b and the finalize-time part of H-03. It requires sources to report at least once per `challengePeriod` and `evidenceTTL >= challengePeriod`, so add that rule to `_validatePolicyConfig` (M-01). Cost: about one more 16-source loop in `finalize`.
   - Decide whether `finalize` re-calls the policy verifier on the finalize-time set. The verifier approved the propose-time set only. Recommended: re-call it when the root differs; `finalize` can then also revert with `VerifierRejected` or `InsufficientGasForVerifier`.
   - Report the finalize-time evidence set. That is additive if it is a new event, breaking if it extends `StateTransitioned`. See section 5, S0.
2. **Add `minParticipationBps` to the policy** (ABI change): `participants * 10_000 >= activeSources * minParticipationBps`, counting active sources in the same loop, with 0 meaning disabled. This is the only way a policy can say "a majority of the configured sources must have reported", and it covers sources whose heartbeat is slower than the challenge window. Its liveness cost is that silent sources block transitions. The policy author picks the value.
3. Either way, document that `minParticipants` is the real collusion threshold and that the registry owner should register policies sized to typical source counts.

**ABI:** (1) changes no signatures (section 5, S0). (2) changes `PolicyConfig`, `Policy`, the `registerPolicy` selector and the `PolicyRegistered` topic (section 5, B1).

### N-02 (Medium): A stale proposal finalizes after its sources flipped, and erases the newer evidence
**Fixed in round 2 (`eb7eb72`)** — regression test: `test_N02_staleProposalCannotFinalizeAfterFlip` in `ArkPass2Regression.t.sol` (originally verified on `4dba7fb` by `test_N02_staleProposalFinalizesAndErasesNewerEvidence`).
`ArkStateEngine.sol:185-208` (no evidence recheck), `:203` (`lastTransitionAt = now`)

**Description.** `finalize` is permissionless and allowed anywhere in `[challengeDeadline, expiresAt]`, a window of up to `evidenceTTL` (30 days maximum). It checks only status, time, `subject.active` and supersession.
- If sources flip after the challenge deadline, the older proposal still finalizes.
- Among competing proposals, the older one always has the earlier `challengeDeadline`, so it wins the race.
- Its finalization sets `lastTransitionAt = now`. That pushes every observation made up to now, including the fresh contrary evidence, below the floor. Recovery needs every source to re-attest plus a full challenge period.

**Exploit (PoC).**
1. P1 OFFLINE is proposed at t=1010 (deadline 1040). Nobody finalizes it.
2. At 1041, A, B and C all report HEALTHY, and P2 HEALTHY (3/3) is proposed.
3. In the same second, a stranger finalizes P1. The state becomes OFFLINE.
4. `proposeTransition(HEALTHY)` now reverts with `InsufficientParticipation(0, 2)`, and P2 reverts with `StaleProposal`.

No key is needed, only timing.

**Remediation:** N-01 remediation 1 (re-aggregate at finalize) fixes this: P1 would fail with `InsufficientQuorum(0, 2)`. Alternatively, cap the finalize window at `challengeDeadline + challengePeriod` rather than `+ evidenceTTL`, which narrows the window but does not close it.
**ABI:** none (section 5, S0).

### N-03 (Medium): The single challenge slot can be pre-empted by an ally of the proposer
**Fixed in round 2 (`eb7eb72`) for early dismissal** — regression test: `test_N03_alliedChallengeCannotPreemptTheWindow` in `ArkPass2Regression.t.sol` (originally verified on `4dba7fb` by `test_N03_alliedChallengePreemptsTheWindow`). Residual lockout when dismissal lands at or after `originalDeadline` tracked in `security/review-pass3.md` as **P3-02**.
`ArkStateEngine.sol:140` (one challenge), `:173-176` (dismissal sets `challengeDeadline = now`)

**Description.**
1. Any stakeholder may take the one challenge slot, including an *agreeing* source.
2. A colluding source challenges in the first second with a junk reason.
3. The resolver correctly dismisses the junk challenge.
4. The proposal is now finalizable at once, ~29 s before its original deadline, and every other stakeholder gets `AlreadyChallenged`.

The honest dissenter's challenge window is gone. The resolver ruled on the junk reason, not on the honest stakeholder's grounds.

**Remediation (no ABI change):**
- On dismissal set `challengeDeadline = max(challengeDeadline, now)`, so the original window is never shortened.
- Allow one further challenge per *distinct* stakeholder while `now <` the original deadline. Track this in a private `mapping(bytes32 => mapping(address => bool))`.
- The worst-case delay stays bounded by `challengePeriod + resolutionTimeout`, because no challenge is accepted after the original deadline.
- `Proposal.challengedAt` then means "latest challenge"; document it.

### N-04 (Medium): While the resolver is silent, any one active source can veto every transition
**Verified (PoC `test_N04_singleSourceVetoWhileResolverSilent`)**
`ArkStateEngine.sol:146-149`, `:228-232`, `:100`

**Description.**
- Resolver timeout fails closed (`Expired(ResolverTimeout)`), which is right for safety.
- But a single active source signer, for example the outvoted minority, can challenge every proposal.
- An expired snapshot can never be re-proposed (`ProposalAlreadyExists`, because the id is deterministic). Each round needs one fresh observation, and the same source challenges again.

Liveness then depends on the resolver alone.

**Mitigation that already exists:** the creator deactivates the griefing source, which removes its right to challenge (shown in the PoC). That does not help when the griefer is the creator or the resolver. The other recovery is a policy migration to a new resolver, which requires the registry owner to have registered a successor.

**Remediation:** document it. Monitor resolver liveness off-chain. Optionally, let the creator (not the resolver) retire an expired snapshot so it can be re-proposed. No ABI change is required.

### N-05 (Medium, trust-model change): Honest third parties can no longer challenge
**Verified (PoC `test_N05_thirdPartiesCannotChallenge`)**
`ArkStateEngine.sol:146-149`

**Description.** Only the subject creator, the policy resolver and active source signers may challenge. The following cannot:
- watchtowers;
- consumers that rely on the state (the parties with the most at stake);
- the proposer;
- a source signer rotated out a moment ago.

This compounds N-01. The proposal that exploits a gap in fresh honest evidence is exactly the one that offline honest sources cannot challenge. That leaves the creator and the resolver as the only defense, and only if they are watching.

**Remediation:** document that consumers must rely on the creator and resolver for dispute coverage, or arrange a channel to them. If permissionless watchtowers are part of the product, add a policy-level challenger mode now (`Policy` struct change). Otherwise accept it.

### N-06 (Low): The resolver alone can veto any proposal
**Fixed in round 2 (`eb7eb72`)** — regression test: `test_N06_resolverCannotChallenge` in `ArkPass2Regression.t.sol` (originally verified on `4dba7fb` by `test_N06_resolverAloneCanVeto`).
`ArkStateEngine.sol:147`, `:165`, `:170-171`

The resolver is an allowed challenger, so it can challenge and then uphold its own challenge. Pass 1 said "resolver plus any challenger can censor"; now the resolver needs no one. The rejected snapshot is also burned.

**Remediation:** remove the resolver from the challenger set, so the accuser and the judge are different parties. This is a one-line change with no ABI impact. Update the roles table in `docs/interfaces.md`.

### N-07 (Info, negative result): Deterministic proposal ids are not a griefing lever
**Verified (PoC `test_N07_frontRunCreatesTheSameProposal`)**
`ArkStateEngine.sol:86-100`

The proposer chooses neither the evidence set nor the id. A front-runner can only create the exact proposal the honest caller would have created: the same id, the same root and the same counts, including dissent. The only field it controls is `proposer`. The honest call reverts with `ProposalAlreadyExists`, which matters only for atomic bundles. A snapshot is burned only through Rejected or Expired, which needs a stakeholder challenge plus a resolver ruling or timeout (N-04, N-06), and one fresh observation from any source unburns it. Opposite targets on one snapshot cannot both pass because `minAgreementBps > 5000`.

### N-08 (Low): The 16-source cap counts every sourceId ever used
**Verified (PoC `test_N08_sourceCapNeverShrinks`)**
`ArkRegistry.sol:202-206`

`sourceCount` never decreases, so deactivated sources keep their slot. After 16 distinct ids, a new operator can only be added by recycling a retired id with a new signer. "monitor-c" then refers to an unrelated operator, which misleads indexers that key on `sourceId`. `getSubjectSources` and the engine loop always pay for all 16 slots.

**Remediation:** document that a `sourceId` names a slot, not an operator, and that `(sourceId, signer, activeSince)` identifies an operator epoch. No ABI change. A true slot release would need a removal function, which is additive.

### N-09 (Low): `resolveChallenge(bool challengeUpheld)` reverses the pass-1 boolean
**Fixed in round 2 (`eb7eb72`)** — regression test: `test_N09_resolutionIsExplicit` in `ArkPass2Regression.t.sol` (originally verified by read on `4dba7fb`).
`ArkStateEngine.sol:161`, `IArkStateEngine.sol:92-101`

In v0, `resolveDispute(id, upheld = true)` meant "the proposal stands". In v1, `resolveChallenge(id, challengeUpheld = true)` means "reject the proposal". The selector changed, so a stale binary or ABI fails loudly with no fallback; there is no silent inversion on-chain. The hazard is at source level: resolver runbooks, multisig transaction builders, SDK wrappers and humans reading "upheld". A wrong boolean is irreversible: Rejected is terminal and burns the snapshot.

**Remediation:** replace the boolean with two explicit functions, `upholdChallenge(bytes32 proposalId)` (→ Rejected) and `dismissChallenge(bytes32 proposalId)` (→ Pending). Keep the `ChallengeResolved` event as is. See section 5, B3.

### N-10 (Info): EIP-712 domain caching and chain-id forks
**Verified (read; A: `test_eip712_chainForkRecomputesSeparator`)**
`ArkEvidence.sol:28-50`

- The separator is cached together with `chainId` and `address(this)`, and recomputed when either changes. `eip712Domain()` reports the live chain id. This is correct.
- On a fork with a new chain id, old signatures stop verifying, which is the intended behaviour.
- Side effect: `computeSubjectId` (`ArkRegistry.sol:227`) and `proposalId` (`ArkStateEngine.sol:90`) include `block.chainid`. After a chain-id change, recomputing a subject id from `(creator, salt)` returns an id that does not exist. SDKs should take subject ids from `SubjectCreated`, not recompute them.

### N-11 (Info): Verifier call reviewed; no issue found
**Verified (read + PoCs `test_I01_*`, `test_L03_*`)**
`ArkStateEngine.sol:324-352`

- `EXTCODESIZE` warms the account before the `gasleft()` guard.
- The guard (`162,380` gas) leaves enough after opcode overhead and warm-access cost that the call forwards the full 150k, since 63/64 of the remainder still exceeds 150k.
- Writing to the 32-byte `out` scratch past the free-memory pointer is allowed under `memory-safe`.
- `result` is only trusted when `returndatasize == 32`.
- Strict `== 1` rejects every non-canonical bool.
- If the engine runs out of gas after the call, the whole transaction reverts (fails closed).

**Hypothesis (not verified against Monad documentation):** Monad reprices cold account and storage access. The warm-up covers the verifier account, but a verifier that reads other cold contracts spends more of its fixed 150k on Monad than on Ethereum. `VERIFIER_GAS_LIMIT` is a protocol constant, not a policy field. Measure the reference verifiers on Monad testnet before relying on 150k.

### N-12 (Info): Deactivation pauses pending proposals; it does not cancel them
**Verified (read; A: `test_inactiveSubject_blocksProposeAndFinalize` asserts this on purpose)**

- After reactivation, a proposal created before deactivation finalizes if it is still within `expiresAt`.
- The creator can no longer challenge it once the deadline has passed.
- The creator's real cancel tools are a challenge before the deadline, a policy migration, or keeping the subject inactive past `expiresAt`.

Document this in the creator runbook.

### N-13 (Info): Policy migration is a creator veto
**Verified (read; A: `test_migration_supersedesPendingProposal`)**
`ArkRegistry.sol:176-187`, `ArkStateEngine.sol:317-318`

Migration supersedes every pending or challenged proposal at once, with no delay. The creator can therefore censor any transition at any time, provided the registry owner has registered a successor. Migration is one-way: only strictly higher versions in the same family are allowed. This fits "the creator is fully trusted for its subject", but consumers should read that phrase as including a unilateral veto, not just control over the source set. Blocking migration while proposals are pending would instead let any proposer stall a migration, so superseding is the better choice. Keep it.

### N-14 (Hypothesis): One-second timestamps on a sub-second chain
`ArkStateEngine.sol:288`, `ArkEvidence.sol:110`, `:162`

If Monad produces several blocks per second with the same `block.timestamp` (not verified here), then:
- evidence landing in a later block of the second in which a transition finalized is excluded (`observedAt <= lastTransitionAt`);
- a source cannot submit two observations in the same second.

Both cost only liveness. Check before the testnet runbook.

### Slither (`security/tools/slither-pass2.txt`, 20 results)

| Detector | Triage |
|---|---|
| shadowing-local (`registerSchema.initialState` vs `initialState()`) | Cosmetic. The parameter could be renamed `initialState_` in the interface; no ABI effect |
| missing-zero-check (`transferOwnership` ×2) | Intended: `address(0)` cancels a pending transfer |
| calls-loop (`_collectEvidence`) | Accepted: ≤16 view calls on an immutable trusted module |
| timestamp (×6) | By design; see N-14 and L-08 |
| assembly (×3) | Reviewed: `_recover` (length checked first), `_collectEvidence` (array shrink), `_callVerifier` (N-11) |
| pragma (2 versions) | Interfaces `^0.8.24`, implementations `0.8.24`. Fine |
| naming-convention (×6) | Constants exposed as functions. Ignore |

Pass 1's `return-bomb` and `low-level-calls` results are gone, consistent with L-03. Aderyn was not retried.

---

## 3. Specific questions from the pass-2 brief

| Question | Answer |
|---|---|
| Proposer picks *when* to propose | Yes, and it matters: N-01 |
| Dissent arriving after the proposal | Not counted. Only a challenge stops the proposal: N-01, N-02 |
| Stale/expired sources dropping out of the denominator | Yes, by design. That is the N-01 lever. Remedy: finalize-time re-aggregation and/or `minParticipationBps` |
| 16-source cap that never shrinks | N-08 (Low) |
| Boundary at exactly `activeSince` / `lastTransitionAt` | Strict `>` on both, consistent with `docs/interfaces.md`. Verified by A's `test_staleEvidence_sameTimestampBoundary` (`lastTransitionAt`) and `test_H03_activeSinceBoundaryIsExclusive` (`activeSince`). N-14 is the Monad caveat |
| Who can NOT challenge | Watchtowers, consumers, proposers, rotated-out signers: N-05 |
| Resolver absence = veto | Yes. Combined with one source it is a liveness veto: N-04. The resolver alone can veto: N-06 |
| Migration supersedes pending proposals | Correct choice (blocking migration would hand a stall to proposers). It is a creator veto: N-13 |
| Deterministic ids: grief by proposing first? | No (N-07). Burning a snapshot needs a challenge plus a ruling or timeout (N-04, N-06) |
| Verifier call: staticcall, gasleft guard, warm-up, return data | Correct (N-11, I-01, L-03). Monad gas pricing is a hypothesis |
| EIP-712 domain caching, chain-id forks | Correct (N-10) |
| Nonce sequencing shared across subjects | Still open (M-02). Two new stall triggers in v1. The global sequence is no longer needed for replay protection |
| Reversed boolean in `resolveChallenge` | Source-level hazard only: N-09 |

---

## 4. Collusion and trust thresholds on v1

| Actor(s) | Can push a false state? | Can block transitions? |
|---|---|---|
| `k >= minAgreeing` colluding source keys | Yes, with N-01 timing whenever `k * 10_000 >= max(k, minParticipants) * bps`, unless challenged and upheld | No (their dissent is counted like any other) |
| One active source signer | No | Only while the resolver is silent (N-04) |
| Subject creator | Yes (it chooses the sources) | Yes: deactivate, migrate (N-12, N-13) |
| Resolver | No (it can only reject) | Yes, alone (N-06), or by going silent once a stakeholder challenges (N-04) |
| Unprivileged actor | Only by finalizing a stale proposal at the right moment (N-02) | Only bundle reverts (M-03, N-07) |
| Registry owner | Not directly. It can publish hostile successor policies, but subjects must opt in | No |

---

## 5. ABI freeze recommendation

**Freeze after the breaking changes B1 to B3.** Each is small. None touches the EIP-712 typehash, so off-chain signers keep signing the same struct.

### Breaking (decide before the freeze)

| # | Change | Exact signature change | Fixes |
|---|---|---|---|
| B1 | Participation measured against the active source set | `PolicyConfig` and `Policy` gain `uint16 minParticipationBps` (after `minAgreementBps`; 0 disables, otherwise `participants * 10_000 >= activeSources * minParticipationBps`, at most 10_000, with active sources counted in the existing loop). This changes the `registerPolicy` selector (currently `0x615cca83`), the `PolicyRegistered` topic and `getPolicy`'s return | N-01, including the case S0 cannot cover: sources that report less often than once per challenge period |
| B2 | Drop the global sequential nonce check | Remove `function nonces(address signer) returns (uint256)` and `error InvalidNonce(address signer, uint256 expected, uint256 provided)`. `submitEvidence` and the typehash are unchanged: `nonce` stays in the signed struct as a signer-chosen value with no on-chain ordering. Keep `EvidenceRecord.nonce` as `uint64` and reject larger values with a new `error NonceOutOfRange(uint256 nonce)` (or widen the field to `uint256`, a struct change). Replay stays blocked by strictly increasing `observedAt` per (subject, source) (`ArkEvidence.sol:107-111`) plus the signer/source binding, and an unlandable item then fails alone. *Minimal alternative:* `nonces(address signer, bytes32 subjectId)` plus `InvalidNonce(address signer, bytes32 subjectId, uint256 expected, uint256 provided)` closes only the cross-subject stall (`test_M02_nonceHeadOfLineAcrossSubjects`); the same-subject stall (`test_M02_expiredItemStallsLaterNonces`) remains | M-02 |
| B3 | Unambiguous resolution | `function resolveChallenge(bytes32 proposalId, bool challengeUpheld)` → `function upholdChallenge(bytes32 proposalId)` (→ Rejected) and `function dismissChallenge(bytes32 proposalId)` (→ Pending). `ChallengeResolved` unchanged | N-09 |

If the lead declines B1, record that `minParticipants` is the collusion threshold and that it is absolute. B3 is the lowest priority of the three; declining it is defensible if resolver tooling is written against v1 only.

### Non-breaking (can land after the freeze, before testnet)

| # | Change | Fixes |
|---|---|---|
| S0 | **Re-aggregate evidence in `finalize`** (N-01 remediation 1). Re-run `_collectEvidence` and require the three thresholds over the current snapshot, reverting with the existing `InsufficientParticipation` / `InsufficientQuorum` / `InsufficientAgreement`. Decide whether `finalize` re-calls the verifier (recommended when the root differs; it can then revert with `VerifierRejected` / `InsufficientGasForVerifier`). Report the finalize-time set either with a new additive event, e.g. `event TransitionFinalizedWith(bytes32 indexed proposalId, bytes32 evidenceRoot, bytes32[] evidenceIds, uint8 agreeing, uint8 participants)`, or by extending `StateTransitioned` with `bytes32 evidenceRoot, uint8 agreeing, uint8 participants`, which is breaking and must then happen before the freeze. This is a behaviour change for SDKs (`finalize` gains revert reasons) and requires sources to report at least once per `challengePeriod` | N-01, N-02, H-02b, H-03 (finalize part) |
| S1 | Dismissal keeps the original window; one challenge per distinct stakeholder before the original deadline | N-03 |
| S2 | Remove the resolver from the challenger set | N-06 |
| S3 | Policy validation: a minimum challenge period (e.g. ≥ 60 s; pick after measuring Monad block times) and `evidenceTTL >= challengePeriod` | M-01 |
| S4 | Idempotent `submitEvidence`: if the computed `evidenceId` already exists, return it instead of reverting (check before `StaleObservation`) | M-03 |
| S5 | Rename interface parameter `initialState` → `initialState_` (names are not part of the selector) | Slither shadowing |

### Accepted as is (document)

- N-04: resolver liveness; the creator can deactivate a griefing source.
- N-05: gated challengers, unless watchtowers are a product requirement. Then add a policy field now, which is breaking.
- N-07, N-08, N-10 to N-14.
- L-01: verifier upgradeability is a registry-owner trust issue.
- L-06, L-07: locator off-chain.
- I-08: no transition graph, unless the product needs one. Adding it later changes `registerSchema`.
- M-05: no hub timelock; consumers pin addresses.
- M-07: creator transfer. Additive; can come in v1.1.
