# Fuzz tests

Stateless property tests against frozen ABI v1, one file per contract (`<Contract>.fuzz.t.sol`, test names `testFuzz_<property>`).

- `ArkEvidence.fuzz.t.sol`: EIP-712 signing round trip and single-field mutation rejection, malformed signature checks (length, high-s, invalid `v`), replay/idempotence, strictly increasing `observedAt` per `(subject, source)`, and `NonceOutOfRange` above `uint64`.
- `ArkRegistry.fuzz.t.sol`: policy config validation bounds (`minParticipants`, `minAgreeing`, `minAgreementBps`, `minParticipationBps`, `challengePeriod >= 60`, `evidenceTTL >= challengePeriod`, `resolutionTimeout`, resolver, verifier).
- `ArkStateEngine.fuzz.t.sol`: threshold maths (`participants`, `agreeing`, `agreementBps`, `participationBps`) verified against an independent reference model at both `proposeTransition` and `finalize` re-check.

Run counts come from `foundry.toml`: `[profile.default.fuzz]` locally, `FOUNDRY_PROFILE=ci` in CI.
