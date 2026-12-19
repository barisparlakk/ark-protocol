# ARK Protocol v0.1: Threat Model

Status: pass-1 draft against commit `3cf767b`. Finding IDs (C-/H-/M-/L-/I-) refer to `security/review-pass1.md`.

ARK turns **Evidence → Policy → State Transition**. Authorized sources sign EIP-712 evidence about a subject. A proposer bundles evidence into a transition proposal checked against the subject's immutable policy. After a challenge window, which a resolver may arbitrate, the transition finalizes into `ArkStateEngine` state that consumer contracts read.

## 1. Cryptographic validity is not real-world truth

A valid evidence record proves exactly this:

> At some time before `validUntil`, the key currently or formerly configured for `(subjectId, sourceId)` signed `(evidenceHash, outcome, observedAt, validUntil, nonce)` for this chain and this `ArkEvidence` deployment.

It does **not** prove that:
- the outcome is true;
- the observation actually happened at `observedAt` (it is self-reported, bounded only by `observedAt <= block.timestamp` at submission);
- the raw payload behind `evidenceHash` exists or is retrievable;
- distinct `sourceId`s are independent operators;
- the evidence set used in a proposal is representative of all evidence that exists (H-01).

A finalized state means "a policy's mechanical quorum was met and nobody successfully challenged within the window". Its real-world reliability is bounded by the honesty of the subject creator's source set, the presence of watchful challengers, and the resolver. Consumers must treat ARK state as **attested**, not **true**.

## 2. Actors

| Actor | Capability (today, `3cf767b`) | Trust level | If malicious or compromised |
|---|---|---|---|
| **Registry owner** | Registers schemas and immutable policies, choosing the verifier and resolver per policy. No transfer function. | Trusted for the policy catalog | Registers malicious policies: a colluding resolver, a hostile or upgradeable verifier, `challengePeriod = 0` (M-01), unsatisfiable policies (L-02). Cannot alter existing policies or subjects. Key loss is permanent (M-07). |
| **Hub owner** | `setModules` repoints registry/evidence/engine instantly; single-step `transferOwnership`. | Trusted by anyone who resolves modules through the hub | Redirects hub-resolving consumers to a fake engine that returns any state (M-05). No effect on consumers that pin addresses. |
| **Subject creator** | Creates a subject (any free `subjectId`), picks its policy, adds/rotates/deactivates sources, toggles `active`. Non-transferable. | **Fully trusted for its own subject** | Configures sources it controls (many keys, or one key under many ids, M-09) and pushes any outcome. Deactivates the subject to stop new evidence and proposals, but cannot stop pending ones (M-04). Deactivating its subject can block a shared signer's nonce sequence for other subjects (M-02). |
| **Subject squatter** | Front-runs `createSubject` with the same id. | Untrusted | Becomes the creator of a well-known subject id (H-04). |
| **Source signer** | Signs evidence; nonce is global per signer. | Trusted individually, quorum-checked collectively | Signs false outcomes. A compromised key's already-submitted evidence survives revocation and rotation for its TTL (H-03). Can withhold payloads (L-07). One key can serve many subjects, so compromise spreads across all of them. |
| **Relayer / submitter** | Anyone may submit signed evidence; the submitter is not recorded. | Untrusted | Chooses which pre-signed items land and in what order. Races superseded signatures (M-02b). Front-runs to revert bundles (M-03). Cannot forge evidence. |
| **Proposer** | Anyone may propose with any unexpired evidence of that subject. | Untrusted | Cherry-picks agreeing evidence (H-01). Reuses stale evidence to roll state back (H-02). Uses revoked-source evidence (H-03). Spams competing proposals (L-04). |
| **Challenger** | Anyone may challenge a `Pending` proposal for free, repeatedly after each upheld ruling. | Untrusted; the protocol *depends* on at least one honest one | Freezes any subject indefinitely or hands it to the resolver to censor (C-01). |
| **Resolver** | Per policy, immutable. Decides challenged proposals: upheld restarts the window, rejected kills the proposal. No deadline. | Trusted for liveness and dispute correctness | Rejects every challenged proposal (censorship with any challenger). Goes silent, so challenged proposals stick forever (C-01). Cannot directly force a state. Key loss is permanent for that policy (M-07). |
| **External verifier contract** | Optional per policy; `staticcall` with 150k gas; must return `true`. | Trusted (owner-selected), sandboxed by staticcall | Rejects everything (DoS). An EOA or no-code address bricks the policy (L-01). Return bomb (L-03). Upgradeable logic changes the policy's meaning after registration (L-01). Cannot write state. Gas starvation currently fails closed (I-01). |
| **Off-chain payload storage** | Holds the raw payloads behind `evidenceHash`. | Untrusted for availability, integrity checked by hash | Withholds or loses payloads, leaving challengers blind (L-07). Cannot substitute content without a hash mismatch. |
| **RPC / indexer** | Serves chain state and events to SDKs, bots and UIs. | Untrusted; verify against chain | Serves stale, speculative or forged data, hides proposals from challengers, so challenges are missed. Events currently lack the fields needed to reconstruct proposals without calldata (M-08). |
| **Consumer contract** | Reads `ArkStateEngine.getState`. | n/a (relying party) | Misreads uninitialized, inactive or stale subjects (L-06); resolves the engine through the hub (M-05); trusts a squatted subject id (H-04). |
| **Block proposer / sequencer (Monad validators)** | Orders transactions and sets `block.timestamp`. | Assumed honest-majority BFT | Reorders submit, propose, challenge and finalize races. Skews timestamps within protocol tolerance (hypothesis, L-08). |

## 3. Assets

1. **Integrity of finalized subject state**: `currentState`, `version`, `lastTransitionId`. This is the primary asset; consumers act on it.
2. **Liveness of transitions**: the ability of a correct transition to finalize in bounded time.
3. **Source authorization set** per subject, and source signer keys.
4. **Policy catalog immutability**: a policy's meaning must not change after subjects bind to it.
5. **Subject identity**: `subjectId → creator`, the binding consumers rely on.
6. **Evidence commitments** and the availability of their off-chain payloads.
7. **Admin keys**: registry owner, hub owner, resolvers.
8. **Signer nonce sequences**: liveness of a signer's evidence stream.

There are no tokens and no custodied funds in v0.1. A native-currency challenge bond (C-01 remediation) would introduce a funds asset.

## 4. Trust boundaries

```mermaid
flowchart LR
  subgraph OFF["Off-chain (untrusted transport)"]
    SRC["Source signers<br/>(EIP-712 keys)"]
    PAY[("Payload storage<br/>raw evidence")]
    REL["Relayers / submitters"]
    PROP["Proposers"]
    CH["Challengers / watchers"]
    IDX["RPC / indexers"]
  end

  subgraph ADMIN["Privileged keys"]
    RO["Registry owner"]
    HO["Hub owner"]
    RES["Resolver (per policy)"]
    CR["Subject creator (per subject)"]
  end

  subgraph CHAIN["Monad (on-chain)"]
    HUB["ArkHub<br/>module directory"]
    REG["ArkRegistry<br/>schemas · policies · subjects · sources"]
    EV["ArkEvidence<br/>EIP-712 verify · nonces · commitments"]
    ENG["ArkStateEngine<br/>propose · challenge · resolve · finalize"]
    VER["External verifier<br/>(staticcall, 150k gas)"]
    CON["Consumer contracts"]
  end

  SRC -- "signs evidence (TB1: key custody)" --> REL
  SRC -. "publishes payload (TB2: availability)" .-> PAY
  REL -- "submitEvidence (permissionless)" --> EV
  EV -- "isAuthorizedSource / getPolicy" --> REG
  PROP -- "proposeTransition (permissionless)" --> ENG
  ENG -- "getEvidence" --> EV
  ENG -- "getSubject / getPolicy / isValidState" --> REG
  ENG -- "verify() (TB3: owner-chosen code)" --> VER
  CH -- "challenge (free, permissionless)" --> ENG
  CH -. "fetch payload" .-> PAY
  IDX -. "events / state (TB5: data integrity)" .-> CH
  RES -- "resolveDispute (TB4: liveness)" --> ENG
  RO -- "registerSchema / registerPolicy" --> REG
  CR -- "createSubject / configureSource / setSubjectActive" --> REG
  HO -- "setModules (TB6: instant repoint)" --> HUB
  CON -- "getState (pin address!)" --> ENG
  CON -. "module lookup (trusts hub owner)" .-> HUB
```

| Boundary | Crossing | What must hold | Current gaps |
|---|---|---|---|
| TB1 Key custody | Signer → chain | Only the authorized key can produce evidence; revocation takes effect | Revocation not enforced on existing evidence (H-03); one key, many ids (M-09) |
| TB2 Payload availability | Signer → storage → challenger | Payload retrievable and hash-matching for the challenge window | No locator or availability rule (L-07) |
| TB3 Verifier call | Engine → verifier | Bounded, deterministic, fail-closed | Fail-closed today (I-01); return bomb (L-03); code not pinned (L-01); insufficient inputs (M-06) |
| TB4 Dispute | Challenger ↔ resolver | Bounded dispute time; challenges costly enough to deter spam | Free unlimited challenges, no timeout (C-01) |
| TB5 Indexing | Chain → watchers | Watchers see every proposal with its evidence in time | Evidence ids not in events (M-08); source set not readable on-chain (L-09); 30 s windows (M-01) |
| TB6 Module directory | Hub → consumers | Module changes are visible and delayed | Instant `setModules`, single-step owner (M-05) |
| TB7 Subject identity | Creator → registry | The intended creator owns the intended id | Front-run squatting (H-04) |

## 5. Replay and ordering model (verified)

| Replay class | Protection | Status |
|---|---|---|
| Cross-chain | `block.chainid` in the domain, recomputed per call | Protected (I-03) |
| Cross-deployment | `verifyingContract = address(this)` | Protected |
| Cross-subject / cross-source | `subjectId`, `sourceId` in the struct | Protected |
| Same evidence, second submission | `digestUsed` plus the sequential nonce | Protected (I-02, including the `v` encoding variants) |
| Same evidence, second **proposal** | None; evidence is reusable until `validUntil` | **Open** (H-02) |
| Superseded signature for the same nonce | None; first to land wins | **Open** (M-02b) |
| Nonce blocking by third parties | None; one global sequence per signer, so a stalled item delays the signer's pre-signed queue until the signer re-signs | **Open** (M-02) |

## 6. Timing, ordering and finality assumptions

- Windows use `block.timestamp` (seconds). Boundaries were verified by read: challenge while `now < deadline`, finalize while `now >= deadline`, with no overlap.
- **Hypothesis (to confirm against Monad docs before the testnet runbook):** Monad validators can skew timestamps by a small bounded amount and the chain reaches BFT finality within about a second. Off-chain actors must act on finalized blocks only. Policy windows should be minutes, not seconds (M-01).
- The design makes no assumption that Monad parallel execution changes semantics. Per-signer and per-subject hot slots serialize as expected (I-10).
- Same-block ordering is adversarial: submit, propose, challenge and finalize can all be front-run (M-03, L-04).

## 7. Consumer contract read checklist

A contract that reads ARK state must:
1. **Pin** the `ArkStateEngine` address (and the registry used for checks). Do not resolve it through `ArkHub` at read time, or accept that the hub owner is a full trust dependency (M-05).
2. Pin the expected `(subjectId, creator, policyId, schemaId)` from `ArkRegistry.getSubject` at integration time. Do not derive `subjectId` from a name alone (H-04).
3. Check `initialized`. `initialized == false` means the returned state is the schema default, not an attested state.
4. Check `version > 0` if an attested transition is required, and record `lastTransitionId` to detect changes.
5. Enforce **freshness**: `block.timestamp - updatedAt <= maxAge` for your use case. ARK state does not expire on-chain (L-06).
6. Check `ArkRegistry.getSubject(subjectId).active` if a deactivated subject should be treated as unknown. `getState` does not report it.
7. Remember that `Pending` proposals may finalize at any time after their deadline. Do not act on `TransitionProposed` events as if they were final.
8. Treat the state as **attested by the subject's configured sources**, not as ground truth (section 1).

## 8. Out of scope / not modeled in pass 1

- The off-chain SDK, signer key management, payload storage service, frontend and deployment scripts (not present in `3cf767b`).
- Economic design of a challenge bond (depends on the C-01 remediation choice).
- Formal verification and fuzzing/invariant campaigns.
