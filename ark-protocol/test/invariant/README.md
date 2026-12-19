# Invariant tests

Stateful tests driven through handler contracts: `handlers/<Name>Handler.sol`, suites `<Name>.invariant.t.sol`, invariants `invariant_<property>`.

Not written yet: they land after the ABI freeze.

- `[profile.*.invariant]` in `foundry.toml` sets runs and depth. `fail_on_revert = false`; handlers bound their own inputs and track ghost state.
- Planned invariants: a subject's state version only increases and only on `finalize`; a finalized state is always a valid state of the subject's schema; a signer nonce never decreases and each digest is accepted at most once; a policy never changes after registration; hub modules change only through the owner.
