# ARK Protocol ABI v1 Candidate: Security Review, Pass 3 (Core Hardening Round 2)

Commit range reviewed: `5490c63..ee398a8`, merged at `eb7eb72` ("Merge core hardening round 2 (ABI v1 candidate)") on branch `integration/abi-v1`.
Scope: `src/**` (full line-by-line review of round-2 diff and complete implementation), `test/core/**`, `test/mocks/ArkStateConsumer.sol`, `security/poc/**`, `docs/interfaces.md`, `docs/storage-layout.md`.
Line references are to `eb7eb72`.
Method: adversarial manual review against focus areas (a)–(f), Foundry PoCs (`security/poc/ArkPass3Findings.t.sol`), `forge inspect` storage-layout and ABI selector/topic verification against `docs/storage-layout.md` and `docs/interfaces.md`, and Slither 0.11.6 (`security/tools/slither-pass3.txt`).

Each finding is labeled **Verified (PoC)**, **Verified (read)** or **Hypothesis**. This is an internal review pass, not an external audit. See `security/README.md`.

PoC suite (run from `ark-protocol/` with `FOUNDRY_TEST=security/poc forge test -vvv`):
- `security/poc/ArkPass2Regression.t.sol`: 34 regression tests (pass-1 and pass-2 fixes, expected to fail if a fix regresses).
- `security/poc/ArkPass2Findings.t.sol`: 4 tests for accepted-as-is design trade-offs (N-04, N-05, N-07, N-08).
- `security/poc/ArkPass3Findings.t.sol`: 6 PoCs for pass-3 findings. Each **passes while the issue is present**.

---

## 0. Summary

Core hardening round 2 (`5490c63..ee398a8`) landed all three pass-2 breaking changes (B1 `minParticipationBps`, B2 unordered uint64 `nonce`, B3 `upholdChallenge` / `dismissChallenge`) and all six non-breaking changes (S0 finalize-time re-aggregation and verifier re-call + `StateTransitioned` evidence fields, S1 dismissal keeps original deadline + one challenge per distinct stakeholder, S2 resolver excluded from challenging, S3 `challengePeriod >= 60` and `evidenceTTL >= challengePeriod`, S4 idempotent `submitEvidence`, S5 parameter rename). All 34 pass-2 regression tests pass.

Pass-3 adversarial review found **no Critical or High vulnerabilities**, **2 Medium findings**, **2 Low findings**, and **1 bundled Info finding**:

- **P3-01 (Medium):** A `Pending` proposal whose finalize re-check failed stays `Pending` until `expiresAt` (up to 30 days) even though its challenge window closed permanently at `originalDeadline`. Brand-new evidence submitted hours or days later finalizes through that dormant proposal in the **same block** with a **0-second challenge window**, even with `minParticipationBps = 10_000`. In addition, anyone can choose the finalize moment within `[challengeDeadline, expiresAt]`: when `minParticipationBps == 0` or `minParticipationBps * minAgreementBps <= 50_000_000`, a colluding minority whose proposal was blocked at `challengeDeadline` can finalize during any 1-second lapse in honest sources' evidence.
- **P3-02 (Medium):** Residual N-03 bypass. While a proposal is in `Challenged` status, no other stakeholder may call `challenge()`, yet `originalDeadline` keeps ticking. Under the default policy (`challengePeriod = 60`, `resolutionTimeout = 60`), an allied source can submit a junk challenge in the proposal's own second; if the resolver takes its allowed timeout to dismiss (or two colluding keys chain junk challenges across `originalDeadline`), `originalDeadline` has elapsed on dismissal and honest stakeholders never get a single second to challenge.
- **P3-03 (Low):** Incomplete S3/M-01 validation: `registerPolicy` enforces `challengePeriod >= 60` and `evidenceTTL >= challengePeriod`, but still accepts `resolutionTimeout = 1`, which gives an online resolver 1 second before any stakeholder challenge forces `Expired(ResolverTimeout)`.
- **P3-04 (Low):** `submitEvidence` checks the observation window and current policy TTL before checking `_records[evidenceId].exists`, so retrying an already-landed item across a `validUntil` boundary or TTL-shortening migration reverts instead of returning the existing `evidenceId` (documented behavior, minor idempotency edge).
- **P3-05 (Info):** Minor ABI, indexer, and operational notes (error bps parameter width `uint16` vs `uint256`, `Proposal` vs event field ordering, private `_challengers` / `_MIN_CHALLENGE_PERIOD`, `ChallengeResolved` omitting `challenger`, `evidenceTTL == challengePeriod` zero-slack boundary, verifier `getProposal` visibility difference).

**ABI freeze recommendation (section 5):** See the explicit decision table. **Freeze ABI v1 as is** if P3-01 and P3-02 are remediated with their non-breaking options (or accepted/documented); **freeze after breaking change B4** only if the lead elects concurrent per-challenger resolution for P3-02 (to keep the strict `challengePeriod + resolutionTimeout` worst-case delay bound) or adds a new `ExpiryReason` variant for P3-01.

---

## 1. Findings table

| ID | Severity | Status | Location (`eb7eb72`) | Summary | PoC | ABI change to fix? |
|---|---|---|---|---|---|---|
| P3-01 | **Medium** | Verified (PoC) | `ArkStateEngine.sol:148-150`, `:199-244` | Dormant `Pending` proposals allow 0-second challenge-window finalization of brand-new evidence and minority lapse-timing inside `[challengeDeadline, expiresAt]` | `test_P3_01_dormantProposalBypassesChallengeWindow`, `test_P3_01b_minorityFinalizesDuringHonestEvidenceLapse` | No (grace cap) / Minor enum (new `ExpiryReason`) |
| P3-02 | **Medium** | Verified (PoC) | `ArkStateEngine.sol:146`, `:148-150`, `:162`, `:180-191` | Allied junk challenge locks out all honest stakeholders whenever dismissal lands at or after `originalDeadline` (residual N-03) | `test_P3_02_alliedChallengeLocksOutHonestStakeholders`, `test_P3_02b_chainedAlliedChallengesDefeatFastResolver` | No (Option A: pause clock) / Yes (Option B: per-challenger resolution) |
| P3-03 | **Low** | Verified (PoC) | `ArkRegistry.sol:144` | `resolutionTimeout = 1` still accepted (incomplete S3/M-01 floor) | `test_P3_03_oneSecondResolutionTimeoutAccepted` | No |
| P3-04 | **Low** | Verified (PoC) | `ArkEvidence.sol:105-116` | Idempotent `submitEvidence` reverts on already-recorded items after `validUntil` or TTL-shortening migration | `test_P3_04_idempotentRelayRevertsAfterBoundaryOrMigration` | No |
| P3-05 | **Info** | Verified (read) | `IArkStateEngine.sol:67-68,86-87,101-108,122-123,133,135`, `ArkStateEngine.sol:53,107-114,218-220`, `ArkRegistry.sol:20,143` | ABI ergonomics, indexer notes, zero-slack `evidenceTTL == challengePeriod`, and verifier visibility difference | none | Optional cosmetic (`InsufficientParticipationShare` uint16 → uint256) |

---

## 2. Detailed findings

### P3-01 (Medium): Dormant `Pending` proposals allow zero-challenge-window instant finalization of brand-new evidence (and minority lapse-timing)
**Verified (PoC `test_P3_01_dormantProposalBypassesChallengeWindow`, `test_P3_01b_minorityFinalizesDuringHonestEvidenceLapse`)**
`ArkStateEngine.sol:148-150`, `:199-244`

**Description.**
`finalize` re-runs `_aggregate` on whatever evidence is latest at the moment of finalization (`ArkStateEngine.sol:216`) and allows finalization anywhere in `[challengeDeadline, expiresAt]`, where `expiresAt = challengeDeadline + evidenceTTL` (up to **30 days**). A failed re-check reverts without closing the proposal, leaving it `Pending` until `expiresAt`, while `challenge()` is permanently closed once `block.timestamp >= originalDeadline` (`ArkStateEngine.sol:148-150`).

This creates two concrete attack surfaces:
1. **Zero-challenge-window bypass (even with `minParticipationBps = 10_000`).** Consider a subject resting in `HEALTHY` (version 1) under a policy with `challengePeriod = 60s` and `evidenceTTL = 1 day` (or 30 days). A brief false alarm or transient blip creates a `HEALTHY -> OFFLINE` proposal `P`. Ten seconds later the system recovers and all sources report `HEALTHY`. Because the subject is already `HEALTHY`, no transition occurs and `P` is never superseded. Stakeholders see that the finalize re-check blocks `P`, so nobody challenges before `originalDeadline`. `P` remains `Pending` for up to `evidenceTTL`. Hours or days later, brand-new `OFFLINE` evidence (from compromised keys or a new incident with unseen payloads) can be submitted and finalized through `P` in the **exact same block** with **0 seconds** of challenge window. Neither the creator nor honest sources get a chance to inspect the new evidence or call `challenge()`.
2. **Minority lapse-timing inside `[challengeDeadline, expiresAt]`.** Anyone may choose the exact second to call `finalize` within `[challengeDeadline, expiresAt]`. Even when `minParticipationBps` is non-zero, whenever `minParticipationBps == 0` or `minParticipationBps * minAgreementBps <= 50_000_000` (for example 5 sources, `minParticipationBps = 6000`, `minAgreementBps = 6000` → 3 of 5 participating and 2 of 3 agreeing = 40% of active sources), a colluding minority whose proposal was blocked by honest dissent at `challengeDeadline` can refresh its own reports and wait inside `[challengeDeadline, expiresAt]` for any 1-second gap where two honest sources' evidence lapses before their next heartbeat lands, then finalize immediately with no new challenge window.

**Impact.**
Defeats the `challengePeriod >= 60` safety guarantee (S3) for any `(version, fromState, toState)` that experienced an unchallenged blocked proposal within the preceding `evidenceTTL`, and leaves a residual minority-capture timing lever when honest sources do not keep evidence continuously valid through `expiresAt` or when `minParticipationBps * minAgreementBps <= 50_000_000`.

**Recommended fix.**
1. **Cap the finalization window** (`ArkStateEngine.sol:113`, `:186`): bound `expiresAt` to `challengeDeadline + min(evidenceTTL, MAX_FINALIZE_GRACE)` (e.g., a short grace window rather than up to 30 days). **ABI impact: none** (changes runtime deadline formula and `IArkStateEngine` NatSpec only).
2. **Allow permissionless expiry of blocked proposals past `challengeDeadline`** (`ArkStateEngine.sol:260-264`): once `block.timestamp >= proposal.challengeDeadline`, allow `expireProposal` to expire a `Pending` proposal if `_aggregate` currently fails (either reusing `FinalizationWindowElapsed` with no ABI change, or adding a new `ExpiryReason.EvidenceFailed` enum variant, which is a minor ABI change for indexers/SDKs).
3. **Operational / policy guidance (always apply):** Document that policies guarding against minority capture should set `minParticipationBps` such that `minParticipationBps * minAgreementBps > 50_000_000` (and/or `minAgreeing > activeSources / 2`), keep `evidenceTTL` close to `challengePeriod`, and ensure sources keep evidence valid through `finalize` or re-attest before expiry.

---

### P3-02 (Medium): Allied junk challenge locks out all honest stakeholders whenever dismissal lands at or after `originalDeadline` (residual N-03 bypass)
**Verified (PoC `test_P3_02_alliedChallengeLocksOutHonestStakeholders`, `test_P3_02b_chainedAlliedChallengesDefeatFastResolver`)**
`ArkStateEngine.sol:146`, `:148-150`, `:162`, `:180-191`

**Description.**
Round 2 (S1) fixed N-03's *early-dismissal* case: dismissing a challenge before `originalDeadline` no longer shrinks `challengeDeadline` to `now`, and other stakeholders may still challenge while `block.timestamp < originalDeadline`. However, two rules interact to preserve the lockout whenever the resolver does not dismiss near-instantly:
1. `challenge()` requires `proposal.status == ProposalStatus.Pending` (`ArkStateEngine.sol:146`). While a proposal is `Challenged`, every other stakeholder reverts with `InvalidProposalStatus(proposalId, Challenged)`.
2. `originalDeadline = proposal.proposedAt + policy.challengePeriod` (`ArkStateEngine.sol:148`) continues ticking in wall-clock time while the proposal is `Challenged`.

Consequently, every second the resolver spends reviewing an allied junk challenge is subtracted from honest stakeholders' challenge window:
- Under the protocol's own default policy (`challengePeriod = 60`, `resolutionTimeout = 60`, 3 sources, `minAgreeing = 2`, `minAgreementBps = 6000`), two colluding sources A and B propose `OFFLINE` (even with honest source C dissenting `HEALTHY`, 2/3 = 6666 bps still passes the finalize re-check, so a challenge is C's only defense).
- In the proposal's own second (`t0`), colluding `signerA` calls `challenge(pid, keccak256("junk"))`.
- Honest `signerC` and `creator` cannot challenge while `status == Challenged`.
- When the resolver dismisses the junk challenge at `t0 + 60` (still within `resolveBy`), `block.timestamp >= originalDeadline`, so both `signerC` and `creator` immediately revert with `ChallengeWindowClosed`, and `finalize(pid)` succeeds in the same second. Neither honest stakeholder ever had 1 second to challenge.
- Even if the resolver responds in half the window (30s), the second colluding key (`signerB`, which the attacker already controls whenever `minAgreeing >= 2`) immediately submits a second junk challenge at `t0 + 30`, carrying `Challenged` past `originalDeadline`.

`ArkPass2Regression.t.sol`'s `test_N03_alliedChallengeCannotPreemptTheWindow` did not catch this because the resolver dismissed in 0 seconds (`_skip(0)` between `challenge` and `dismissChallenge`).

**Impact.**
Restores N-03 challenge pre-emption against any resolver whose realistic response time is `>= challengePeriod / k` (where `k` is the number of colluding source keys, `k >= 2`), and against any policy where `resolutionTimeout >= challengePeriod` with a single colluding key. Honest sources (which have no admin power to deactivate colluding keys or migrate the policy) are left with no recourse.

**Recommended fix.**
Two options with a clear latency vs ABI trade-off:
- **Option A — Pause the challenge clock while `Challenged` (No ABI change):** Track cumulative paused seconds in a private mapping `mapping(bytes32 proposalId => uint64) private _pausedDuration`. In `dismissChallenge`, add `nowTs - proposal.challengedAt` to `_pausedDuration[proposalId]`, set `effectiveDeadline = proposal.proposedAt + policy.challengePeriod + _pausedDuration[proposalId]`, and update `challengeDeadline = effectiveDeadline` (and `expiresAt = challengeDeadline + evidenceTTL`). In `challenge()`, compare `block.timestamp >= originalDeadline + _pausedDuration[proposalId]`. Every stakeholder then always gets the full `challengePeriod` of `Pending` time. Trade-off: worst-case finalization delay grows from `challengePeriod + resolutionTimeout` to `challengePeriod + K * resolutionTimeout` (at most 17 distinct stakeholders; note that keying `_challengers` by `sourceId` for sources rather than `address` also prevents a creator from exceeding 17 via key rotation).
- **Option B — Concurrent challenges with per-challenger resolution (Breaking ABI change):** Allow distinct stakeholders to record challenges while `status == Challenged` before `originalDeadline` (or store active challengers per proposal) and resolve each explicitly via `upholdChallenge(bytes32 proposalId, address challenger)` / `dismissChallenge(bytes32 proposalId, address challenger)` (returning to `Pending` only when all open challenges are dismissed, and including `challenger` in `ChallengeResolved`). Preserves the strict `challengePeriod + resolutionTimeout` worst-case bound while eliminating lockout completely. Must land **before** ABI v1 freeze if chosen.

---

### P3-03 (Low): `resolutionTimeout = 1` still accepted (incomplete S3/M-01 validation)
**Verified (PoC `test_P3_03_oneSecondResolutionTimeoutAccepted`)**
`ArkRegistry.sol:139-144`

**Description.**
Round 2 (S3) added `_MIN_CHALLENGE_PERIOD = 60` (`ArkRegistry.sol:20`) and enforced `challengePeriod >= 60` (`:139`) and `evidenceTTL >= challengePeriod` (`:143`), fixing 1-second challenge and TTL windows. However, line 144 still checks only:
```solidity
if (config.resolutionTimeout == 0 || config.resolutionTimeout > MAX_DURATION) revert InvalidPolicy();
```
A policy with `challengePeriod = 60`, `evidenceTTL = 120`, and `resolutionTimeout = 1` is accepted. (`ArkPass2Regression.t.sol:241-247` tested all three set to `1` in one call, which reverted on `challengePeriod = 1`.)

**Impact.**
Misconfiguration hazard by the trusted registry owner: with a 1-second `resolutionTimeout`, an online resolver (especially a multisig or off-chain arbiter) cannot respond before `resolveBy`, turning any single stakeholder challenge into a guaranteed `Expired(ResolverTimeout)` veto.

**Recommended fix.**
Enforce `config.resolutionTimeout < _MIN_CHALLENGE_PERIOD` (or rename to `_MIN_WINDOW = 60` and enforce it on both `challengePeriod` and `resolutionTimeout`).
**ABI impact:** None.

---

### P3-04 (Low): Idempotent `submitEvidence` reverts on already-recorded items across expiry or TTL-shortening migration
**Verified (PoC `test_P3_04_idempotentRelayRevertsAfterBoundaryOrMigration`)**
`ArkEvidence.sol:105-116`

**Description.**
In `submitEvidence`, the idempotent early return `if (_records[evidenceId].exists) return evidenceId;` (`ArkEvidence.sol:116`) runs *after* `subject.active`, `_checkWindow` (`validUntil >= block.timestamp` and `span <= policy.evidenceTTL`), and `NonceOutOfRange`. If a front-runner lands an item in the final valid second (`block.timestamp == validUntil`) and the honest relayer's transaction lands 1 second later, or if the creator migrates the subject to a shorter-TTL policy after the item landed, the retry reverts with `InvalidObservationWindow` or `EvidenceTTLExceeded` instead of returning `evidenceId`.

**Impact.**
Low. `IArkEvidence.sol:78-80` explicitly documents this ordering, and in both cases the item would no longer pass `_collectEvidence` anyway. It only affects relayers or bundles expecting unconditional idempotency for already-recorded items.

**Recommended fix.**
Accept as documented (avoids paying ~3,000 gas for `ecrecover` on malformed/expired inputs), or move `hashEvidence` + `_recover` + `if (_records[evidenceId].exists) return evidenceId;` before `_checkWindow` and `subject.active` if unconditional idempotency is preferred.
**ABI impact:** None.

---

### P3-05 (Info): ABI, indexer, and operational observations before freeze
**Verified (read + `forge inspect`)**

1. **Error parameter width inconsistency (`IArkStateEngine.sol:133` vs `:135`):** `InsufficientParticipationShare(uint256 participants, uint256 activeSources, uint16 minParticipationBps)` uses `uint16` for basis points, whereas sibling `InsufficientAgreement(uint256 agreeing, uint256 participants, uint256 requiredBps)` uses `uint256`. Purely cosmetic; harmonizing `uint16` → `uint256` changes the error selector (`0x4967c93e`) and would need to happen before ABI freeze if desired.
2. **Field order difference between `Proposal` struct and events (`IArkStateEngine.sol:67-68` vs `:86-87`, `:122-123`):** `Proposal` stores `(uint8 participants, uint8 agreeing)`, whereas `TransitionProposed` and `StateTransitioned` emit `(uint8 agreeing, uint8 participants)`. Indexers and SDKs should decode by field name, not position.
3. **Private visibility of `_challengers` (`ArkStateEngine.sol:53`) and `_MIN_CHALLENGE_PERIOD` (`ArkRegistry.sol:20`):** Neither has a public getter. Frontends checking whether a stakeholder already challenged must replay `TransitionChallenged` logs or simulate `challenge()`. Adding views later (`hasChallenged(bytes32, address)`, `MIN_CHALLENGE_PERIOD()`) is additive and non-breaking.
4. **Multiple `TransitionChallenged` / `ChallengeResolved` logs per proposal (`IArkStateEngine.sol:91-108`):** Under S1, a proposal can emit several challenge/dismissal pairs. `ChallengeResolved` does not carry `challenger`, but because at most one challenge is active at a time, log order uniquely pairs each `ChallengeResolved` with the immediately preceding `TransitionChallenged`. Also, `challenge`, `upholdChallenge`, and `dismissChallenge` do not check `_isSuperseded`, so they can emit events on an already-superseded proposal until `expireProposal` is called; `finalize` still reverts `StaleProposal` and `expireProposal` still expires it as `Superseded` (no safety impact).
5. **Zero-slack boundary when `evidenceTTL == challengePeriod` (`ArkRegistry.sol:143`):** Allowed by policy validation, but unless evidence submission and `proposeTransition` land in the exact same second with full TTL and `finalize` lands at exact `challengeDeadline`, sources must re-attest during the challenge window for `finalize` to succeed.
6. **Verifier state visibility across calls (`ArkStateEngine.sol:107-114`, `:218-220`):** During `proposeTransition`, `_callVerifier` runs *before* `_proposals[proposalId]` is written (`getProposal(proposalId).status == None`). During `finalize`, `getProposal(proposalId).status == Pending`. Custom verifier implementations must not assume `getProposal` is populated on the first call.

---

## 3. Focus-area verification summary

| Focus area | Result | Notes |
|---|---|---|
| (a) Minority / single signer forcing a transition | **1 finding (P3-01)** | A single signer cannot force a transition when `minAgreeing >= 2` (enforced by `_signerSource` binding and `_collectEvidence` dedupe). A colluding minority still has a timing lever within `[challengeDeadline, expiresAt]` when `minParticipationBps == 0` or `minParticipationBps * minAgreementBps <= 50_000_000`, and any dormant `Pending` proposal bypasses `challengePeriod` (P3-01). |
| (b) Replay / double counting without sequential nonce | **No exploitable bug; 1 Low edge (P3-04)** | Strictly increasing `observedAt` per `(subject, source)`, signer/source binding (`_signerSource`), defensive signer dedupe in `_collectEvidence`, canonical signature checks (`v ∈ {27,28}`, low-s, 65 bytes), and `evidenceId` uniqueness prevent replay and rollback. Superseded landed items return `evidenceId` without modifying `latestEvidenceId`; unlanded older items revert `StaleObservation`; rotated-in epochs have `activeSince >= latestObservedAt` for prior blocks, so old evidence cannot block new valid observations (`observedAt > activeSince`). |
| (c) Challenge flow (unbounded extension, griefing, `challengedAt`) | **1 Medium finding (P3-02), 1 Low (P3-03)** | Unbounded window extension is prevented: `originalDeadline = proposedAt + challengePeriod` never moves, so every challenge occurs before `originalDeadline` and finalization is bounded by `proposedAt + challengePeriod + resolutionTimeout`. `challengedAt` is only read when `status == Challenged` and updated on each challenge; no misuse found. Resolver is barred from challenging even if also creator or source signer (`ArkStateEngine.sol:154`). However, locking out other challengers while `Challenged` lets allied junk challenges consume `originalDeadline` (P3-02), and `resolutionTimeout = 1` is still accepted (P3-03). |
| (d) Finalize re-check (verifier 63/64 rule, returndata, lock paths) | **No bug found** | `_callVerifier` warms the verifier with `EXTCODESIZE` before `gasleft() >= 150_000 * 64 / 63 + 10_000` (`162_380`), copies at most 32 bytes, requires `success && returndatasize == 32 && result == 1`, and fails closed if post-verifier writes run out of gas. A verifier rejecting a changed evidence set reverts `finalize` without permanently locking the subject (creator can deactivate a rogue source, or wait for `expiresAt` and re-propose). |
| (e) Arithmetic / casts (`uint8` fields, bps maths) | **No bug found** | `MAX_SOURCES_PER_SUBJECT = 16` caps `activeSources`, `participants`, and `agreeing` at `16 <= 255`, so all `uint8` casts (`ArkStateEngine.sol:128,130,240,242`) are lossless. Cross-multiplied bps math (`<= 16 * 10_000 = 160_000` in `uint256`) cannot overflow, divide by zero, or round down exploitably. `uint64(block.timestamp) + uint32` durations cannot overflow `uint64`. |
| (f) Storage layout & event shapes for indexers | **Verified clean; Info notes (P3-05)** | Verified via `forge inspect <Contract> storageLayout` and `methodIdentifiers|events|errors` against `docs/storage-layout.md` and `docs/interfaces.md`: zero drift across all 4 contracts and 5 interfaces. Removing `nonces` eliminated the only hot-path slot shared across subjects. Minor indexer notes documented in P3-05. |

---

## 4. Slither pass-3 triage (`security/tools/slither-pass3.txt`)

Command: `uvx --from slither-analyzer slither . --exclude-dependencies --filter-paths "lib/|test/|script/|security/"` (Slither 0.11.6, 9 contracts, 102 detectors, 21 results vs 20 in pass 2).

| Detector | Delta vs pass 2 | Triage |
|---|---|---|
| `shadowing-local` | **Gone** (-1) | Fixed by S5 (`initialState` → `initialState_`). |
| `missing-zero-check` (×2) | Unchanged | Intended: `address(0)` cancels a pending two-step ownership transfer (`ArkHub.sol:46`, `ArkRegistry.sol:53`). |
| `calls-loop` (×2) | **+1** (`finalize`) | Accepted: `_collectEvidence` performs ≤16 view calls to the immutable trusted `ArkEvidence` contract, now called from both `proposeTransition` and `finalize`. |
| `timestamp` (×7) | **+1** (`dismissChallenge`), `resolveChallenge` → `_resolvable` | By design; all protocol windows are whole-second `block.timestamp` comparisons (see N-14, L-08). |
| `assembly` (×3) | Unchanged | Reviewed: `_recover` (length checked first), `_collectEvidence` (in-place shrink of allocated `ids`), `_callVerifier` (bounded 32-byte `staticcall`, scratch at `mload(0x40)`). |
| `pragma` (×1) | Unchanged | Implementations pin `0.8.24`, interfaces allow `^0.8.24`. |
| `naming-convention` (×6) | Unchanged | UPPER_CASE constants exposed as interface getters. |

---

## 5. ABI freeze recommendation

**Recommendation: Freeze ABI v1 as is if P3-01 and P3-02 are handled with their non-breaking options; otherwise freeze after the single breaking change B4 below (and optional C1/C2).**

None of the pass-3 findings require changes to `IArkHub`, `IArkRegistry`, `IArkEvidence`, `IArkVerifier`, or the EIP-712 `EVIDENCE_TYPEHASH`. The only freeze decision is on `IArkStateEngine`:

| Decision | Option | ABI impact | Trade-off |
|---|---|---|---|
| **P3-02 (allied challenge lockout)** | **Option A (recommended if freezing now):** Pause the challenge deadline clock while `Challenged` using a private mapping `_pausedDuration[proposalId]`. | **None** | Preserves ABI v1 verbatim; increases worst-case delay from `challengePeriod + resolutionTimeout` to `challengePeriod + K * resolutionTimeout` (`K <= 17`). |
| **P3-02 (allied challenge lockout)** | **Option B (breaking change B4):** Allow concurrent challenges before `originalDeadline` and resolve per challenger: `upholdChallenge(bytes32 proposalId, address challenger)` / `dismissChallenge(bytes32 proposalId, address challenger)` + `challenger` in `ChallengeResolved`. | **Breaking** (`IArkStateEngine` selectors & event topic) | Closes lockout while preserving the strict `challengePeriod + resolutionTimeout` worst-case bound. Must land **before** freeze if chosen. |
| **P3-01 (dormant proposal bypass)** | **Option 1 (non-breaking):** Cap `expiresAt` grace window (`challengeDeadline + min(evidenceTTL, grace)`) and/or allow `expireProposal` past `challengeDeadline` when `_aggregate` fails using existing `FinalizationWindowElapsed`. | **None** | Limits or eliminates dormant-proposal window without touching ABI. |
| **P3-01 (dormant proposal bypass)** | **Option 2 (minor ABI change C1):** Add `ExpiryReason.EvidenceFailed` for expiring proposals past `challengeDeadline` whose finalize re-check fails. | **Breaking/Additive enum** (`ExpiryReason`) | Cleaner indexer semantics; must land before freeze if chosen. |
| **P3-03 (`resolutionTimeout = 1`)** | Enforce `resolutionTimeout >= 60` in `ArkRegistry._validatePolicyConfig`. | **None** | Can land before or after freeze. |
| **P3-05 (cosmetic C2)** | Harmonize `InsufficientParticipationShare`'s 3rd arg `uint16` → `uint256` to match `InsufficientAgreement`. | **Breaking error selector** | Purely cosmetic; skip if freezing now, or fold in only if B4/C1 lands. |

**Bottom line:** If the lead adopts **Option A** for P3-02, **Option 1** for P3-01, and the non-breaking floor for P3-03, **ABI v1 is ready to freeze as is** at `eb7eb72` (with those three non-breaking behavioral fixes landing in `src/` before testnet). If the lead wants **Option B** (B4) for P3-02 to keep the strict `challengePeriod + resolutionTimeout` bound, land B4 first and then freeze ABI v1.
