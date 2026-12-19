# Fuzz tests

Stateless property tests, one file per contract: `<Contract>.fuzz.t.sol`, test names `testFuzz_<property>`.

Not written yet: they land after the ABI freeze so they target the final signatures.

- Base on `forge-std/Test.sol`. Bound inputs with `bound()`, not `vm.assume()`, unless the rejected space is tiny.
- Run counts come from `foundry.toml`: `[profile.default.fuzz]` locally, `FOUNDRY_PROFILE=ci` in CI.
- Planned targets: EIP-712 digest and signature recovery (malleable `s`, bad `v`, wrong length), nonce and replay rules, evidence TTL bounds, quorum and agreement math in `proposeTransition`.
