# Gas benchmarks

Focused hot-path benchmarks with +10% regression bounds on frozen ABI v1 in `ArkGas.t.sol`:

- `submitEvidence` (cold first write and warm overwrite)
- `proposeTransition` (16 sources, without and with a 140k-gas verifier)
- `finalize` (16 sources, unchanged evidence set and changed evidence set with 140k-gas verifier)

Run with `forge test --match-path 'test/gas/*' -vv` to inspect logged gas numbers.
