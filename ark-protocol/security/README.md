# ARK Protocol: Security Review Material

> **Not production-ready. Not audited. Requires an independent external audit before any mainnet or value-bearing deployment.**
> This directory holds an internal review pass. It is not an audit, a certification or a guarantee. Absence of a finding here does not mean absence of a bug.

## Scope

- **Pass 1** (`review-pass1.md`): commit `3cf767b` (baseline scaffold). In scope: `src/**`, `test/ArkProtocol.t.sol`, `README.md`, `docs/storage-layout.md`.
- **Pass 2** (`review-pass2.md`): commit `4dba7fb` (ABI v1 candidate, branch `integration/abi-v1`). In scope: `src/**`, `test/core/**`, `docs/interfaces.md`, and the status of every pass-1 finding.
- **Pass 3** (`review-pass3.md`): commits `5490c63..ee398a8`, merged at `eb7eb72` (core hardening round 2, branch `integration/abi-v1`). Round 2 fixed N-01, N-02, N-03, N-06, N-09, H-02b, H-03, M-01, M-02, and M-03 (regression tests in `poc/ArkPass2Regression.t.sol`). In scope: `src/**`, `test/core/**`, `test/mocks/ArkStateConsumer.sol`, `security/poc/**`, `docs/interfaces.md`, `docs/storage-layout.md`.
- Out of scope in all passes: `lib/` (forge-std), `script/`, SDK, frontend, off-chain services.

## Method

1. Manual line-by-line review of every in-scope file against the protocol's locked architecture decisions.
2. Proof-of-concept Foundry tests for every finding that can be exercised on-chain (`security/poc/`).
3. Static analysis with Slither 0.11.6 (via `uvx --from slither-analyzer`). Raw output: `security/tools/slither.txt` (pass 1), `security/tools/slither-pass2.txt` (pass 2), and `security/tools/slither-pass3.txt` (pass 3); triage is in each review. Aderyn could not be run in pass 1 (`security/tools/aderyn.txt`) and was not retried.
4. Threat model: `docs/threat-model.md`.

Findings are labeled **Verified (PoC)**, **Verified (read)** or **Hypothesis**.

## Files

| Path | Content |
|---|---|
| `review-pass1.md` | Pass 1: ranked findings with an ABI-impact table, exploit scenarios and remediations |
| `review-pass2.md` | Pass 2: status of every pass-1 finding on v1, new findings (N-01..N-14, updated for round-2 fixes), ABI freeze recommendation |
| `review-pass3.md` | Pass 3: adversarial review of core hardening round 2 (`5490c63..ee398a8`, `eb7eb72`), findings P3-01..P3-05, ABI freeze recommendation |
| `poc/ArkPass2Base.sol` | Shared fixture (extends `test/core/ArkTestBase.sol`) and PoC verifier contracts |
| `poc/ArkPass2Regression.t.sol` | 34 regression tests: each fixed pass-1 and pass-2 attack (including round-2 fixes for N-01, N-02, N-03, N-06, N-09, H-02b, H-03, M-01, M-02, M-03) replayed on v1, **expected to fail** |
| `poc/ArkPass2Findings.t.sol` | 4 tests for accepted-as-is design trade-offs (N-04, N-05, N-07, N-08). Each **passes while the behavior is present** |
| `poc/ArkPass3Findings.t.sol` | 6 PoCs for pass-3 findings (P3-01..P3-04). Each **passes while the issue exists** |
| `tools/slither.txt` | Raw Slither output, pass 1 (absolute paths replaced with `<worktree>`) |
| `tools/slither-pass2.txt` | Raw Slither output, pass 2 |
| `tools/slither-pass3.txt` | Raw Slither output, pass 3 |
| `tools/slither-version.txt` | Slither version check |
| `tools/aderyn.txt` | Failed aderyn attempts, verbatim |
| `../docs/threat-model.md` | Actors, assets, trust boundaries, consumer checklist |

## Running the PoCs

From `ark-protocol/`:

```bash
FOUNDRY_TEST=security/poc forge test -vvv
```

The PoCs build on the core fixture `test/core/ArkTestBase.sol`, so a fixture change can break them.

- A failing test in `ArkPass2Regression.t.sol` (34 tests) means a fix regressed.
- `ArkPass2Findings.t.sol` (4 tests) documents accepted-as-is properties (N-04, N-05, N-07, N-08).
- A failing test in `ArkPass3Findings.t.sol` (6 tests) usually means the issue was fixed. Do not "repair" it to pass again: re-check the fix, then move it to a regression file as a negative test (`vm.expectRevert`).

The pass-1 PoCs (`ArkPass1PoC.t.sol`, pinned to `3cf767b`) no longer compile against v1 and were removed; see `review-pass2.md` section 1 for where each one went. They remain in git history: `git show 4dba7fb:ark-protocol/security/poc/ArkPass1PoC.t.sol`.

`test_I03_eip712DigestMatchesStandard` uses the Foundry cheatcode `eip712HashTypedData` (available in forge 1.10.1, not declared in forge-std 1.9.7's `Vm.sol`), declared locally through a small interface.

## What an external audit must cover

At minimum:

1. **Dispute game design**: challenger gating, multi-stakeholder challenge lockout while `Challenged` (P3-02), resolver powers and timeouts (including `resolutionTimeout` floor P3-03), liveness under an offline resolver (C-01, N-03 to N-06).
2. **Quorum semantics**: snapshot and finalize timing within `[challengeDeadline, expiresAt]`, dormant-proposal challenge-window bypass (P3-01), `minParticipationBps` sizing, collusion thresholds, source independence and Sybil resistance, signer uniqueness, on-chain source visibility (H-01, N-01, N-02, M-09, L-09).
3. **Evidence lifecycle**: freshness, binding to subject version, reuse across proposals, finalize-time re-aggregation and verifier re-call, revocation and rotation semantics (H-02, H-02b, H-03).
4. **EIP-712 and nonce scheme**: the final typehash, domain (including ERC-5267), unordered `uint64` nonce model, idempotent relay ordering (M-02, M-03, P3-04, I-02 to I-04).
5. **Access control and key management**: registry owner, hub owner, resolvers, subject creators; 2-step transfers, timelocks, migration paths (M-05, M-07).
6. **External verifier integration**: interface completeness, code pinning, gas and returndata handling, fail-closed guarantees (M-06, L-01, L-03, I-01).
7. **Subject identity and front-running** across all permissionless entry points (H-04, M-03, L-04).
8. **Event and ABI completeness** for indexers and challengers, and the off-chain challenger/watchtower design (M-08, L-07).
9. **Monad-specific assumptions**: timestamp semantics, finality, RPC block states, gas accounting differences, parallel-execution hot spots (L-08, I-10).
10. **Consumer integration guidance** and an example consumer contract (L-06, threat model section 7).
11. Fuzzing and invariant testing of the state machine (version monotonicity, no finalize without quorum, no state change without finalize), plus a review of the deployment scripts and the final deployed bytecode against the reviewed commit.
