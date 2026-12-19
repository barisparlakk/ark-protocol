# ARK Protocol: Threat Model (ABI v1 candidate)

Status: pass-3 revision against commit `eb7eb72` (core hardening round 2, ABI v1 candidate). Finding IDs refer to `security/review-pass1.md` (C-/H-/M-/L-/I-), `security/review-pass2.md` (N-), and `security/review-pass3.md` (P3-). Earlier versions of this document are in git history.

ARK turns **Evidence → Policy → State Transition**. Authorized sources sign EIP-712 evidence about a subject. Anyone may propose a transition. The engine reads the **latest evidence of every active source** and checks it against the subject's current, immutable policy version. After a challenge window—which only subject stakeholders (never the policy resolver) may use, once per distinct stakeholder before the original deadline, and which a resolver arbitrates within a deadline—`finalize` **re-aggregates the evidence and re-checks every policy threshold** (and re-calls the policy verifier if the evidence root changed) before committing state into `ArkStateEngine` for consumer contracts to read.

## 1. Cryptographic validity is not real-world truth

A counted evidence record proves exactly this:

> The key that is **currently** configured for `(subjectId, sourceId)` signed `(evidenceHash, outcome, observedAt, validUntil, nonce)` for this chain and this `ArkEvidence` deployment. The record is that source's latest, observed after both the source's last reconfiguration and the subject's last transition, and was still within `validUntil` and the current policy TTL **when the proposal was made and when it was finalized**.

It does **not** prove that:
- the outcome is true;
- the observation happened at `observedAt` (it is self-reported, bounded only by `observedAt <= block.timestamp` at submission);
- the raw payload behind `evidenceHash` exists or is retrievable (L-07);
- distinct `sourceId`s are independent operators (one key per source is enforced; one operator running many keys is not);
- silent sources would have agreed, unless the policy enforces `minParticipationBps` high enough that `minParticipationBps * minAgreementBps > 50_000_000` (residual timing risk P3-01).

A finalized state means "at propose time and again at finalize time, a policy's thresholds over the fresh evidence were met, and no stakeholder challenge was upheld before the deadline". Consumers must treat ARK state as **attested**, not **true**.

## 2. Actors

| Actor | Capability on v1 | Trust level | If malicious or compromised |
|---|---|---|---|
| **Registry owner** | Registers schemas and immutable, versioned policies (each policy has at most one successor), choosing resolver and verifier. Two-step ownership. | Trusted for the policy catalogue | Publishes weak policies (`minParticipationBps = 0` with low `minParticipants`, 1-second `resolutionTimeout` P3-03) or hostile successors. Subjects must opt in by migrating. Cannot change existing policies, subjects or proposals. Controls whether a recovery successor exists (needed for resolver rotation). |
| **Hub owner** | `setModules` repoints the directory instantly, with no wiring check. Two-step ownership. | Trusted only by consumers that resolve modules through the hub | Redirects hub-resolving consumers to a fake engine (M-05). No effect on consumers that pin addresses. |
| **Subject creator** | Creates a subject whose id is derived from `(creator, salt)`. Configures, rotates and deactivates sources. Toggles `active`. Migrates to a newer policy version in the same family. May challenge (unless it is also the policy resolver). Not transferable. | **Fully trusted for its own subject**, including a unilateral veto | Pushes any outcome through the sources it controls. Vetoes any pending transition by migrating (N-13), deactivating (N-12) or challenging. Key loss: the subject can no longer be administered. |
| **Source signer** | Signs evidence with a signer-chosen `uint64` nonce (unordered; no global nonce sequence). Its latest observation per subject counts. May challenge proposals of subjects where it is an active source (unless it is also the policy resolver). | Trusted individually, quorum-checked collectively | Signs false outcomes. Colluding keys can exploit a slow resolver by occupying the single active `Challenged` slot across `originalDeadline` (P3-02), or finalize a blocked/dormant proposal during an honest evidence lapse when `minParticipationBps * minAgreementBps <= 50_000_000` (P3-01). Can veto every transition while the resolver is silent (N-04), until the creator deactivates it. |
| **Relayer / submitter** | Anyone may relay signed evidence in any nonce order; relaying an already-recorded `evidenceId` is an idempotent no-op (within validity/TTL checks, P3-04). | Untrusted | Withholds a newer observation while relaying an older one until another relayer submits the newer item. Cannot stall a signer's later items (M-02 fixed), break bundles via duplicate relay (M-03 fixed), forge evidence, or roll `latestEvidenceId` back. |
| **Proposer** | Anyone may propose a target state. The engine chooses the evidence. | Untrusted | Chooses **when** to snapshot (mitigated by finalize re-check and `minParticipationBps`; residual dormant-proposal risk P3-01). Front-running creates the identical proposal (N-07). Cannot omit dissent or reuse evidence older than the last transition. |
| **Finalizer** | Anyone may finalize in `[challengeDeadline, expiresAt]`. `finalize` re-aggregates evidence, re-checks every threshold, and re-calls the verifier if the evidence root changed. | Untrusted | Can choose the exact finalize moment within `[challengeDeadline, expiresAt]`; with a dormant `Pending` proposal, can finalize brand-new evidence in the same block with 0s challenge window or time finalization into a brief honest-evidence lapse (P3-01). |
| **Challenger** | Subject creator or an active source signer of the subject; **never the policy resolver** (even if also creator or source signer; N-06 fixed). One challenge per distinct eligible stakeholder before the original deadline (`proposedAt + challengePeriod`). | Stakeholders only (excluding resolver) | Watchtowers, consumers, proposers and rotated-out signers **cannot** challenge (N-05). Allied junk challenges can still lock out honest stakeholders if dismissal lands at or after `originalDeadline` (P3-02). While the resolver is silent, one active source can veto every round (N-04). |
| **Resolver** | Per policy version. `upholdChallenge` (→ Rejected) or `dismissChallenge` (→ Pending; never shortens `challengeDeadline`) within `resolutionTimeout`. **Cannot challenge** (N-06 fixed). | Trusted for dispute correctness and liveness | Silent: challenged proposals expire (`ResolverTimeout`), which fails closed but turns any stakeholder's challenge into a veto (N-04). Rotation needs a successor policy and creator migration. |
| **External verifier** | Optional per policy. `staticcall` with exactly 150k gas, guarded by a pre-check so it cannot be starved. Only 32 bytes of return data are read. Called at `proposeTransition`, and again at `finalize` if the finalize-time `evidenceRoot` differs. | Trusted (owner-selected), sandboxed | Rejects everything (DoS for the policy). An upgradeable verifier changes the policy's meaning after registration (L-01; a code-hash pin would not stop a proxy). Cannot write state, return-bomb, or be starved into approving (I-01, L-03). |
| **Off-chain payload storage** | Holds raw payloads behind `evidenceHash`. | Untrusted for availability | Withholds payloads, so challengers argue blind (L-07). |
| **RPC / indexer** | Serves events and state. | Untrusted; verify against chain | Hides proposals from stakeholders, so challenge windows are missed. Events carry both propose-time (`TransitionProposed`) and finalize-time (`StateTransitioned`) evidence sets (M-08 fixed). |
| **Consumer contract** | Reads `getState`. Cannot challenge. | Relying party | See the checklist in section 7. Depends on the creator, active sources, and finalize re-check for dispute coverage (N-05). |
| **Monad validators** | Order transactions and set `block.timestamp`. | Assumed honest-majority BFT | Reorder submit, propose, challenge and finalize. Timestamp granularity versus block time is a hypothesis (N-14, L-08). |

## 3. Assets

1. **Integrity of finalized subject state**: `currentState`, `version`, `lastTransitionAt`, `lastTransitionId`.
2. **Liveness of transitions**: a correct transition finalizes in bounded time.
3. **Source authorization set** per subject, and source signer keys.
4. **Policy catalogue immutability** and the integrity of each policy version chain.
5. **Subject identity**: `subjectId = f(chainid, registry, creator, salt)`.
6. **Evidence commitments** and the availability of their off-chain payloads.
7. **Admin keys**: registry owner, hub owner, resolvers, subject creators.

There are no tokens, bonds or custodied funds in v1.

## 4. Trust boundaries

```mermaid
flowchart LR
  subgraph OFF["Off-chain (untrusted transport)"]
    SRC["Source signers<br/>(EIP-712 keys)"]
    PAY[("Payload storage<br/>raw evidence")]
    REL["Relayers"]
    PROP["Proposers / finalizers"]
    WT["Watchtowers / consumers<br/>(cannot challenge)"]
    IDX["RPC / indexers"]
  end

  subgraph ADMIN["Privileged keys"]
    RO["Registry owner"]
    HO["Hub owner"]
    RES["Resolver (per policy version)"]
    CR["Subject creator"]
  end

  subgraph CHAIN["Monad (on-chain)"]
    HUB["ArkHub<br/>directory"]
    REG["ArkRegistry<br/>schemas · policy versions · subjects · sources"]
    EV["ArkEvidence<br/>EIP-712 · latest per source"]
    ENG["ArkStateEngine<br/>aggregate · challenge · resolve · re-check & finalize"]
    VER["External verifier<br/>(staticcall, 150k, guarded)"]
    CON["Consumer contracts"]
  end

  SRC -- "signs (TB1)" --> REL
  SRC -. "payload (TB2)" .-> PAY
  REL -- "submitEvidence (idempotent)" --> EV
  EV -- "isAuthorizedSource / getPolicy" --> REG
  PROP -- "proposeTransition / finalize (TB8: timing)" --> ENG
  ENG -- "getLatestEvidence (every active source)" --> EV
  ENG -- "getSubject / getSubjectSources / getPolicy" --> REG
  ENG -- "verify() (TB3)" --> VER
  SRC -- "challenge (active source)" --> ENG
  CR -- "challenge" --> ENG
  RES -- "upholdChallenge / dismissChallenge (TB4)" --> ENG
  WT -. "must ask a stakeholder (TB4)" .-> CR
  IDX -. "events (TB5)" .-> WT
  RO -- "registerSchema / registerPolicy" --> REG
  CR -- "createSubject / configureSource / setSubjectActive / migrateSubjectPolicy" --> REG
  HO -- "setModules (TB6)" --> HUB
  CON -- "getState (pin address)" --> ENG
  CON -. "module lookup (trusts hub owner)" .-> HUB
```

| Boundary | Crossing | What must hold | Status on v1 (`eb7eb72`) |
|---|---|---|---|
| TB1 Key custody | Signer → chain | Only the configured key's evidence counts; revocation takes effect | Fixed at propose and finalize time (H-03 fixed via finalize re-check) |
| TB2 Payload availability | Signer → storage → challenger | Payload retrievable for the challenge window | Open (L-07): off-chain convention only |
| TB3 Verifier call | Engine → verifier | Bounded, fail-closed, cannot be starved | Holds at both propose and finalize re-call (I-01, L-03, N-11). Upgradeability is owner trust (L-01) |
| TB4 Dispute | Stakeholder ↔ resolver | Bounded dispute time; an honest party can contest a wrong proposal | Bounded: one challenge per distinct eligible stakeholder before the original deadline, resolver excluded from challenging (N-06 fixed), dismissal never shortens window (N-03 early-dismissal fixed), `resolutionTimeout` fails closed; finalize re-check blocks proposals whose evidence flipped, lapsed, or was revoked without needing a challenge. Gaps: third parties excluded (N-05), silent resolver plus one source vetoes (N-04), allied challenge lockout when dismissal lands at/after `originalDeadline` (P3-02), `resolutionTimeout = 1` accepted (P3-03) |
| TB5 Indexing | Chain → watchers | Watchers see every proposal and finalization with its evidence in time | Events complete (M-08; `StateTransitioned` carries finalize-time evidence set). `challengePeriod >= 60` enforced (M-01 fixed for challenge/TTL; `resolutionTimeout = 1` open as P3-03) |
| TB6 Module directory | Hub → consumers | Changes visible and delayed | Two-step owner. No timelock or wiring check (M-05): pin addresses |
| TB7 Subject identity | Creator → registry | The intended creator owns the intended id | Fixed (H-04) |
| TB8 Snapshot and finalize timing | Proposer / finalizer → engine | Both proposal and finalization reflect the source set's current view | Hardened: finalize re-checks all thresholds (`minParticipationBps` added; N-01, N-02, H-02b, H-03 fixed). Residual risks: anyone can choose the finalize moment within `[challengeDeadline, expiresAt]` (policies should set `minParticipationBps`), dormant `Pending` proposals allow 0s challenge-window finalization of new evidence (P3-01), and sources must keep evidence valid through finalize or re-attest |

## 5. Replay and ordering model

| Replay / ordering class | Protection | Status |
|---|---|---|
| Cross-chain | `block.chainid` in the cached-and-rechecked domain separator | Protected (I-03, N-10) |
| Cross-deployment | `verifyingContract = address(this)` | Protected |
| Cross-subject / cross-source | `subjectId`, `sourceId` in the struct | Protected |
| Same evidence, second submission | `evidenceId` uniqueness checked before `StaleObservation`; returns existing `evidenceId` with no state change or event | Protected and idempotent (M-03 fixed; boundary caveat P3-04) |
| Older unlanded signature | Strictly increasing `observedAt` per `(subject, source)` + signer/source binding | Protected (`StaleObservation`) |
| Same evidence, second proposal | Deterministic `proposalId` over the evidence snapshot; `ProposalAlreadyExists` even after Rejected or Expired | Protected. A burned snapshot needs one fresh observation (N-07) |
| Old evidence after a transition | `observedAt > lastTransitionAt` | Protected (H-02) |
| Nonce head-of-line blocking | `nonces` removed; `nonce` is a signer-chosen `uint64` (`NonceOutOfRange` above `type(uint64).max`) | **Fixed** (M-02 / B2) |
| Proposal ordering / stale finalize | `finalize` re-aggregates evidence and re-checks thresholds (and verifier if root changed) | **Fixed** (N-02 / S0; residual finalize-moment selection and dormant-proposal bypass in P3-01) |

## 6. Timing, ordering and finality assumptions

- Windows use `block.timestamp` in whole seconds.
  - Challenge is allowed while `now < proposedAt + challengePeriod` (the original deadline); finalize while `challengeDeadline <= now <= expiresAt`.
  - Resolve (`upholdChallenge` / `dismissChallenge`) is allowed while `now <= challengedAt + resolutionTimeout`; expiry after that.
  - There is no overlap (verified by boundary tests).
  - Evidence boundaries are strict: `observedAt > lastTransitionAt` and `observedAt > activeSince`.
  - Policy validation enforces `60 <= challengePeriod <= 30 days` and `challengePeriod <= evidenceTTL <= 30 days`.
- **Finalize re-check and residual timing risks.**
  - Every finalized transition empties the participant set (`lastTransitionAt = now`).
  - **Sources must keep evidence valid through finalize or re-attest**: because `finalize` re-runs `_aggregate`, evidence whose `validUntil` passes before `finalize` is dropped. Policies with `evidenceTTL == challengePeriod` leave zero slack unless sources re-attest during the challenge window (P3-05).
  - **Anyone can choose the finalize moment within `[challengeDeadline, expiresAt]`; policies should set `minParticipationBps`**: a failed re-check leaves the proposal `Pending` until `expiresAt`. If `minParticipationBps == 0` (or `minParticipationBps * minAgreementBps <= 50_000_000`), a colluding minority can wait for a brief lapse in honest sources' evidence and finalize immediately, and any dormant `Pending` proposal can finalize brand-new evidence in the same block with 0s challenge window (P3-01).
- **Hypothesis (to confirm against Monad documentation before the testnet runbook):** Monad produces several blocks per second, and `block.timestamp` may repeat across them. Evidence in a later block of the same second as a finalization is not counted (N-14). Monad's cold-access gas pricing reduces what a 150k verifier budget buys (N-11). Off-chain actors must act on finalized blocks only.
- The design makes no assumption that Monad parallel execution changes semantics. Since `nonces` was removed, **no hot-path storage slot is shared across subjects**: `_states[subjectId]`, `_proposals[proposalId]`, and `latestEvidenceId[subjectId][sourceId]` are all isolated per subject.

## 7. Consumer contract read checklist

A contract that reads ARK state must:
1. **Pin** the `ArkStateEngine` and `ArkRegistry` addresses. Do not resolve them through `ArkHub` at read time (M-05).
2. Pin `(subjectId, creator, policy family)` at integration time. Take `subjectId` from `SubjectCreated` or `computeSubjectId(creator, salt)` on the same chain. Never derive it from a name alone.
3. Check `initialized` and `version > 0` if an attested transition is required. Record `lastTransitionId` to detect changes.
4. Enforce **freshness**: `block.timestamp - lastTransitionAt <= maxAge`. State does not expire on-chain.
5. Check `ArkRegistry.getSubject(subjectId).active` and the current `policyId` if a deactivated or migrated subject should be treated as unknown.
6. Never act on `TransitionProposed`. Only `StateTransitioned` and `getState` are final.
7. Understand who can dispute: you cannot challenge. Only the subject creator and active source signers can (the policy resolver cannot challenge; N-05, N-06). If your use case needs a dispute channel, arrange it with the creator, and note the finalize-time evidence re-check.
8. Understand the effective collusion threshold: prefer policies with `minParticipationBps` set (ideally `minParticipationBps * minAgreementBps > 50_000_000`) and `minParticipants` sized to the subject's source count, and note that anyone can choose the finalize moment within `[challengeDeadline, expiresAt]` (P3-01).
9. Treat the state as **attested by the subject's configured sources at propose and finalize time**, not as ground truth (section 1).

## 8. Out of scope / not modeled

- SDK, signer key management, the payload storage service, frontend and deployment scripts.
- Economic dispute design. v1 has no bond, so challenge spam is bounded by stakeholder gating, one challenge per distinct eligible stakeholder before the original deadline (resolver excluded), and the finalize-time evidence re-check.
- Formal verification and fuzzing/invariant campaigns (`test/fuzz`, `test/invariant` are placeholders).
- Monad-specific timing and gas behaviour (hypotheses above).
