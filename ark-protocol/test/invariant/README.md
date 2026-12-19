# Invariant tests

Stateful campaigns driven through handler contracts under `handlers/`:

- `ArkProtocol.invariant.t.sol` + `handlers/ArkProtocolHandler.sol` (`fail_on_revert = false`): multi-subject campaign with bounded actors (creator, resolver, 5 source signers, outsider) covering honest/dissenting/stale evidence, idempotent replay, propose, challenge, uphold, dismiss, finalize, expire, time warps, and subject/source activation toggles. Asserts version monotonicity, finalize-only state changes and schema validity, finalize timing/status bounds, finalize-time policy thresholds, resolver challenge exclusion and per-stakeholder single challenge, strictly increasing `observedAt`, at most one finalized proposal per `(subject, version)` + single passing target per snapshot, EVM event-log timeline replay, and the P3-02 cumulative Pending challenge window property.
- `ArkStrict.invariant.t.sol` + `handlers/ArkStrictHandler.sol` (`fail_on_revert = true`): narrower campaign where every handler action checks documented preconditions before calling the protocol directly, failing immediately if any preconditioned action reverts unexpectedly.

Run counts and depth come from `[profile.*.invariant]` in `foundry.toml` (`FOUNDRY_PROFILE=ci` for CI).
