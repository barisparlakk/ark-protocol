# ARK Protocol ABI v1 (frozen)

These files are the frozen v1 ABI of the four core contracts, exported with
`forge inspect <Contract> abi --json` (forge 1.10.1, solc 0.8.24, via_ir).

- `ArkRegistry.json`
- `ArkEvidence.json`
- `ArkStateEngine.json`
- `ArkHub.json`

The SDK, the indexer and the web app build against these files. Any change to a
function, event, error or struct signature is a breaking change: regenerate the
files, bump the ABI version here and update every consumer in the same change.

Regenerate and check for drift:

```sh
for c in ArkHub ArkRegistry ArkEvidence ArkStateEngine; do
  forge inspect "$c" abi --json > "abi/$c.json"
done
git diff --exit-code abi/
```

Events are part of the ABI: the protocol timeline must be rebuildable from
events alone (`docs/interfaces.md`).
