# ARK Protocol: Security Review Material

> **Not production-ready. Not audited. Requires an independent external audit before any mainnet or value-bearing deployment.**
> This directory holds an internal review pass. It is not an audit, a certification or a guarantee. Absence of a finding here does not mean absence of a bug.

## Scope (pass 1)

- Commit reviewed: `3cf767b` ("Vendor forge-std v1.9.7 for test tooling"), on top of `5e53001` (scaffold).
- In scope: `src/ArkHub.sol`, `src/ArkRegistry.sol`, `src/ArkEvidence.sol`, `src/ArkStateEngine.sol`, `src/interfaces/*`, `test/ArkProtocol.t.sol`, `README.md`, `docs/storage-layout.md`.
- Out of scope: `lib/` (forge-std), deployment scripts, SDK, frontend, off-chain services (none exist at this commit).
- Hardening changes being made in parallel to `src/` are **not** covered. A pass 2 will review them.

## Method

1. Manual line-by-line review of every in-scope file against the protocol's locked architecture decisions.
2. Proof-of-concept Foundry tests for every finding that can be exercised on-chain: `security/poc/ArkPass1PoC.t.sol`.
3. Static analysis with Slither 0.11.6 (via `uvx --from slither-analyzer`). The raw output is in `security/tools/slither.txt` and the triage is in the review. Aderyn could not be run (`security/tools/aderyn.txt`).
4. Threat model: `docs/threat-model.md`.

Findings are labeled **Verified (PoC)**, **Verified (read)** or **Hypothesis**.

## Files

| Path | Content |
|---|---|
| `review-pass1.md` | Ranked findings with an ABI-impact table, exploit scenarios and remediations |
| `poc/ArkPass1PoC.t.sol` | 18 PoC tests. Each **passes while the issue exists** |
| `tools/slither.txt` | Raw Slither output (absolute paths replaced with `<worktree>`) |
| `tools/slither-version.txt` | Slither version check |
| `tools/aderyn.txt` | Failed aderyn attempts, verbatim |
| `../docs/threat-model.md` | Actors, assets, trust boundaries, consumer checklist |

## Running the PoCs

From `ark-protocol/`:

```bash
FOUNDRY_TEST=security/poc forge test -vvv
```

The PoCs are **pinned to `3cf767b`**. They will fail or stop compiling as fixes land and the ABI changes. That is expected: a failing PoC after a fix is evidence the fix works. Do not "repair" a PoC to pass again without re-checking the fix. Port the relevant ones into the regression test suite as negative tests (`vm.expectRevert`) instead.

`test_I03_eip712DigestMatchesStandard` uses the Foundry cheatcode `eip712HashTypedData` (available in forge 1.10.1, not declared in forge-std 1.9.7's `Vm.sol`), declared locally through a small interface.

## What an external audit must cover

At minimum:

1. **Dispute game design**: challenge economics and bonding, resolver timeouts and defaults, griefing resistance, liveness under an offline resolver (C-01).
2. **Quorum semantics**: agreement over the authorized source set versus the submitted set, collusion thresholds, source independence and Sybil resistance, signer uniqueness, `minSources` meaning, on-chain source visibility (H-01, M-09, L-02, L-09).
3. **Evidence lifecycle**: freshness, binding to subject version, reuse across proposals, expiry at finalization, revocation and rotation semantics (H-02, H-03).
4. **EIP-712 and nonce scheme**: the final typehash, domain (including ERC-5267), nonce model (unordered or scoped), cancellation, relayer behavior (M-02, M-03, I-02 to I-04).
5. **Access control and key management**: registry owner, hub owner, resolvers, subject creators; 2-step transfers, timelocks, migration paths (M-05, M-07).
6. **External verifier integration**: interface completeness, code pinning, gas and returndata handling, fail-closed guarantees (M-06, L-01, L-03, I-01).
7. **Subject identity and front-running** across all permissionless entry points (H-04, M-03, L-04).
8. **Event and ABI completeness** for indexers and challengers, and the off-chain challenger/watchtower design (M-08, L-07).
9. **Monad-specific assumptions**: timestamp semantics, finality, RPC block states, gas accounting differences, parallel-execution hot spots (L-08, I-10).
10. **Consumer integration guidance** and an example consumer contract (L-06, threat model section 7).
11. Fuzzing and invariant testing of the state machine (version monotonicity, no finalize without quorum, no state change without finalize), plus a review of the deployment scripts and the final deployed bytecode against the reviewed commit.
