# ARK Protocol: Threat Model (ABI v1 candidate)

Status: pass-2 revision against commit `4dba7fb` (ABI v1 candidate). Finding IDs refer to `security/review-pass1.md` (C-/H-/M-/L-/I-) and `security/review-pass2.md` (N-). The pass-1 version of this document (against `3cf767b`) is in git history.

ARK turns **Evidence → Policy → State Transition**. Authorized sources sign EIP-712 evidence about a subject. Anyone may propose a transition. The engine then reads the **latest evidence of every active source** and checks it against the subject's current, immutable policy version. After a challenge window, which only subject stakeholders may use and which a resolver arbitrates within a deadline, the transition finalizes into `ArkStateEngine` state that consumer contracts read.

## 1. Cryptographic validity is not real-world truth

A counted evidence record proves exactly this:

> The key that is **currently** configured for `(subjectId, sourceId)` signed `(evidenceHash, outcome, observedAt, validUntil, nonce)` for this chain and this `ArkEvidence` deployment. The record is that source's latest, observed after both the source's last reconfiguration and the subject's last transition, and was still within `validUntil` and the current policy TTL **when the proposal was made**.

It does **not** prove that:
- the outcome is true;
- the observation happened at `observedAt` (it is self-reported, bounded only by `observedAt <= block.timestamp` at submission);
- the raw payload behind `evidenceHash` exists or is retrievable (L-07);
- distinct `sourceId`s are independent operators (one key per source is enforced; one operator running many keys is not);
- the sources that had not reported yet would have agreed. The denominator is the evidence that was fresh at propose time, not the configured source set (N-01);
- the evidence was still current or valid at finalization. `finalize` does not re-check it (N-02, H-02b, H-03).

A finalized state means "at propose time, a policy's quorum over the fresh evidence was met, and no stakeholder challenge was upheld before the deadline". Consumers must treat ARK state as **attested**, not **true**.

## 2. Actors

| Actor | Capability on v1 | Trust level | If malicious or compromised |
|---|---|---|---|
| **Registry owner** | Registers schemas and immutable, versioned policies (each policy has at most one successor), choosing resolver and verifier. Two-step ownership. | Trusted for the policy catalogue | Publishes weak policies (1-second windows, M-01; low absolute `minParticipants`, N-01) or hostile successors. Subjects must opt in by migrating. Cannot change existing policies, subjects or proposals. Controls whether a recovery successor exists (needed for resolver rotation). |
| **Hub owner** | `setModules` repoints the directory instantly, with no wiring check. Two-step ownership. | Trusted only by consumers that resolve modules through the hub | Redirects hub-resolving consumers to a fake engine (M-05). No effect on consumers that pin addresses. |
| **Subject creator** | Creates a subject whose id is derived from `(creator, salt)`. Configures, rotates and deactivates sources. Toggles `active`. Migrates to a newer policy version in the same family. May challenge. Not transferable. | **Fully trusted for its own subject**, including a unilateral veto | Pushes any outcome through the sources it controls. Vetoes any pending transition by migrating (N-13), deactivating (N-12) or challenging. Deactivating its subject or migrating to a shorter TTL stalls a shared signer's nonce queue on other subjects (M-02). Key loss: the subject can no longer be administered. |
| **Source signer** | Signs evidence. Its latest observation per subject counts. May challenge proposals of subjects where it is an active source. One global nonce sequence across all subjects. | Trusted individually, quorum-checked collectively | Signs false outcomes. `minAgreeing` colluding keys can pass a proposal by timing it right after a transition or while honest evidence has lapsed (N-01). Can pre-empt the single challenge slot for an allied proposal (N-03). Can veto every transition while the resolver is silent (N-04), until the creator deactivates it. |
| **Relayer / submitter** | Anyone may relay signed evidence, in nonce order only. | Untrusted | Delays an item past `validUntil` and so stalls the signer's later items on every subject (M-02). Copies an item to revert someone else's relay (M-03). Cannot forge evidence or choose which of a source's observations counts (only the latest counts). |
| **Proposer** | Anyone may propose a target state. The engine chooses the evidence. | Untrusted | Chooses **when** to snapshot (N-01). Front-running creates the identical proposal (N-07). Cannot omit dissent or reuse evidence older than the last transition. |
| **Finalizer** | Anyone may finalize in `[challengeDeadline, expiresAt]`. | Untrusted | Finalizes a stale proposal after its sources flipped, erasing the newer evidence (N-02). |
| **Challenger** | Subject creator, policy resolver, or an active source signer of the subject. One challenge per proposal, before the deadline. | Stakeholders only | See N-03 and N-04. Watchtowers, consumers and rotated-out signers **cannot** challenge (N-05). |
| **Resolver** | Per policy version. Upholds (Rejected) or dismisses (finalizable at once) within `resolutionTimeout`. May also challenge. | Trusted for dispute correctness and liveness | Alone can veto any proposal: challenge, then uphold (N-06). Silent: challenged proposals expire (`ResolverTimeout`), which fails closed but turns any stakeholder's challenge into a veto (N-04). Rotation needs a successor policy and creator migration. |
| **External verifier** | Optional per policy. `staticcall` with exactly 150k gas, guarded by a pre-check so it cannot be starved. Only 32 bytes of return data are read. | Trusted (owner-selected), sandboxed | Rejects everything (DoS for the policy). An upgradeable verifier changes the policy's meaning after registration (L-01; a code-hash pin would not stop a proxy). Cannot write state, return-bomb, or be starved into approving (I-01, L-03). |
| **Off-chain payload storage** | Holds raw payloads behind `evidenceHash`. | Untrusted for availability | Withholds payloads, so challengers argue blind (L-07). |
| **RPC / indexer** | Serves events and state. | Untrusted; verify against chain | Hides proposals from stakeholders, so challenge windows are missed. Events now carry everything needed (M-08 fixed). |
| **Consumer contract** | Reads `getState`. Cannot challenge. | Relying party | See the checklist in section 7. Depends on the creator and resolver for dispute coverage (N-05). |
| **Monad validators** | Order transactions and set `block.timestamp`. | Assumed honest-majority BFT | Reorder submit, propose, challenge and finalize. Timestamp granularity versus block time is a hypothesis (N-14, L-08). |

## 3. Assets

1. **Integrity of finalized subject state**: `currentState`, `version`, `lastTransitionAt`, `lastTransitionId`.
2. **Liveness of transitions**: a correct transition finalizes in bounded time.
3. **Source authorization set** per subject, and source signer keys.
4. **Policy catalogue immutability** and the integrity of each policy version chain.
5. **Subject identity**: `subjectId = f(chainid, registry, creator, salt)`.
6. **Evidence commitments** and the availability of their off-chain payloads.
7. **Admin keys**: registry owner, hub owner, resolvers, subject creators.
8. **Signer nonce sequences**: the liveness of a signer's evidence stream across all subjects.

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
    EV["ArkEvidence<br/>EIP-712 · nonces · latest per source"]
    ENG["ArkStateEngine<br/>snapshot · challenge · resolve · finalize"]
    VER["External verifier<br/>(staticcall, 150k, guarded)"]
    CON["Consumer contracts"]
  end

  SRC -- "signs (TB1)" --> REL
  SRC -. "payload (TB2)" .-> PAY
  REL -- "submitEvidence (nonce order)" --> EV
  EV -- "isAuthorizedSource / getPolicy" --> REG
  PROP -- "proposeTransition / finalize (TB8: timing)" --> ENG
  ENG -- "getLatestEvidence (every active source)" --> EV
  ENG -- "getSubject / getSubjectSources / getPolicy" --> REG
  ENG -- "verify() (TB3)" --> VER
  SRC -- "challenge (active source)" --> ENG
  CR -- "challenge" --> ENG
  RES -- "challenge / resolveChallenge (TB4)" --> ENG
  WT -. "must ask a stakeholder (TB4)" .-> CR
  IDX -. "events (TB5)" .-> WT
  RO -- "registerSchema / registerPolicy" --> REG
  CR -- "createSubject / configureSource / setSubjectActive / migrateSubjectPolicy" --> REG
  HO -- "setModules (TB6)" --> HUB
  CON -- "getState (pin address)" --> ENG
  CON -. "module lookup (trusts hub owner)" .-> HUB
```

| Boundary | Crossing | What must hold | Status on v1 |
|---|---|---|---|
| TB1 Key custody | Signer → chain | Only the configured key's evidence counts; revocation takes effect | Fixed at propose time (H-03). A proposal created before the revocation still finalizes (H-03 partial) |
| TB2 Payload availability | Signer → storage → challenger | Payload retrievable for the challenge window | Open (L-07): off-chain convention only |
| TB3 Verifier call | Engine → verifier | Bounded, fail-closed, cannot be starved | Holds (I-01, L-03, N-11). Upgradeability is owner trust (L-01) |
| TB4 Dispute | Stakeholder ↔ resolver | Bounded dispute time; an honest party can contest a wrong proposal | Bounded: one challenge, `resolutionTimeout`, fail-closed. Gaps: third parties excluded (N-05), slot pre-emption (N-03), resolver alone vetoes (N-06), silent resolver plus one source vetoes (N-04) |
| TB5 Indexing | Chain → watchers | Watchers see every proposal with its evidence in time | Events complete (M-08). Windows as short as 1 s are accepted (M-01) |
| TB6 Module directory | Hub → consumers | Changes visible and delayed | Two-step owner. No timelock or wiring check (M-05): pin addresses |
| TB7 Subject identity | Creator → registry | The intended creator owns the intended id | Fixed (H-04) |
| TB8 Snapshot timing | Proposer / finalizer → engine | The snapshot reflects the source set's current view | Open: propose-time-only snapshot (N-01), stale finalize (N-02) |

## 5. Replay and ordering model

| Replay / ordering class | Protection | Status |
|---|---|---|
| Cross-chain | `block.chainid` in the cached-and-rechecked domain separator | Protected (I-03, N-10) |
| Cross-deployment | `verifyingContract = address(this)` | Protected |
| Cross-subject / cross-source | `subjectId`, `sourceId` in the struct | Protected |
| Same evidence, second submission | Strictly increasing `observedAt` per (subject, source), plus the sequential nonce | Protected. A duplicate relay reverts (M-03) |
| Same evidence, second proposal | Deterministic `proposalId` over the evidence snapshot; `ProposalAlreadyExists` even after Rejected or Expired | Protected. A burned snapshot needs one fresh observation (N-07) |
| Old evidence after a transition | `observedAt > lastTransitionAt` | Protected (H-02) |
| Superseded signature for the same nonce | First to land wins; only the latest observation counts | Low impact (folded into M-02) |
| Nonce head-of-line blocking | None: one global sequence per signer. Stalls on an inactive subject, an expired item, or a TTL migration | **Open** (M-02; breaking fix B2 in `review-pass2.md` recommended) |
| Proposal ordering | Older proposals reach their deadline first and can finalize after sources flip | **Open** (N-02) |

## 6. Timing, ordering and finality assumptions

- Windows use `block.timestamp` in whole seconds.
  - Challenge is allowed while `now < challengeDeadline`; finalize while `challengeDeadline <= now <= expiresAt`.
  - Resolve is allowed while `now <= challengedAt + resolutionTimeout`; expiry after that.
  - There is no overlap (verified by A's boundary tests).
  - Evidence boundaries are strict: `observedAt > lastTransitionAt` and `observedAt > activeSince`.
- **Snapshot timing.** Every finalized transition empties the participant set. Sources must report again after each transition, and should report at least once per `challengePeriod`. Otherwise the first sources to report decide the next snapshot (N-01).
- **Hypothesis (to confirm against Monad documentation before the testnet runbook):** Monad produces several blocks per second, and `block.timestamp` may repeat across them. Evidence in a later block of the same second as a finalization is not counted (N-14). Monad's cold-access gas pricing reduces what a 150k verifier budget buys (N-11). Off-chain actors must act on finalized blocks only.
- The design makes no assumption that Monad parallel execution changes semantics. Hot slots are `nonces[signer]` (shared across subjects), `_states[subjectId]` and `latestEvidenceId[subjectId][sourceId]`.

## 7. Consumer contract read checklist

A contract that reads ARK state must:
1. **Pin** the `ArkStateEngine` and `ArkRegistry` addresses. Do not resolve them through `ArkHub` at read time (M-05).
2. Pin `(subjectId, creator, policy family)` at integration time. Take `subjectId` from `SubjectCreated` or `computeSubjectId(creator, salt)` on the same chain. Never derive it from a name alone.
3. Check `initialized` and `version > 0` if an attested transition is required. Record `lastTransitionId` to detect changes.
4. Enforce **freshness**: `block.timestamp - lastTransitionAt <= maxAge`. State does not expire on-chain.
5. Check `ArkRegistry.getSubject(subjectId).active` and the current `policyId` if a deactivated or migrated subject should be treated as unknown.
6. Never act on `TransitionProposed`. Only `StateTransitioned` and `getState` are final.
7. Understand who can dispute: you cannot challenge. The subject creator, the policy resolver and the active sources can (N-05). If your use case needs a dispute channel, arrange it with them.
8. Understand the effective collusion threshold: `minAgreeing` colluding source keys can pass a proposal timed into a gap in fresh honest evidence, unless a stakeholder challenges and the resolver upholds (N-01). Prefer policies whose `minParticipants` is close to the subject's source count.
9. Treat the state as **attested by the subject's configured sources at proposal time**, not as ground truth (section 1).

## 8. Out of scope / not modeled

- SDK, signer key management, the payload storage service, frontend and deployment scripts. `script/` was being ported in parallel and was not reviewed.
- Economic dispute design. v1 has no bond, so challenge spam is bounded only by gating and one challenge per proposal.
- Formal verification and fuzzing/invariant campaigns (`test/fuzz`, `test/invariant` are placeholders on `4dba7fb`).
- Monad-specific timing and gas behaviour (hypotheses above).
