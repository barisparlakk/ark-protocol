# Gas benchmarks

Focused benchmarks for hot paths (`submitEvidence`, `proposeTransition` at 2/3/32 evidence items, `finalize`), one scenario per test so `forge snapshot` lines stay comparable.

Not written yet, and `.gas-snapshot` is not committed until the ABI is frozen. Then:

```bash
forge snapshot                 # write .gas-snapshot
forge snapshot --check         # fail if any number moved
forge snapshot --diff          # show the deltas
```
