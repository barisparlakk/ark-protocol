# ARK Protocol — Deployment

> **Status: no Monad Testnet deployment has happened.** All scripts have been run only against a
> local Anvil node (chain 31337). The Monad Testnet commands below are written down for later and
> have not been run.

These docs target the **ABI v1** contracts described in [`interfaces.md`](interfaces.md).

Deployment has three steps, plus an optional demo. Each step is a separate command and can be checked before the next:

1. **Deploy** (`script/Deploy.s.sol`): deploys `ArkRegistry` → `ArkEvidence` → `ArkStateEngine` → `ArkHub`, then calls `hub.setModules(...)`. If `ARK_OWNER` is set, it starts a two-step ownership transfer of both the registry and the hub.
2. **Finalize** (`script/finalize-manifest.sh <rpc>`): checks the broadcast receipts, on-chain code, module wiring and ownership, then writes `deployments/<chainId>.json`.
3. **Demo setup** (`script/SetupDemo.s.sol`, optional): registers the API health demo schema, policy, subject and monitor sources.
4. **Demo finalize** (`script/finalize-manifest.sh --demo <rpc>`, optional): checks the demo receipts, reads subject, policy and sources back from chain, and adds a `demo` section to the manifest.

On local Anvil only, `script/demo-local.sh` then runs an end-to-end smoke run (see [Smoke run](#smoke-run-local-anvil-only)).

## Prerequisites

- Foundry 1.10.x (`forge`, `cast`, `anvil`). Built and tested with 1.10.1.
- `jq` and `git` on `PATH` for the finalize step and `script/demo-local.sh`.
- Run every command from the `ark-protocol/` directory.
- `forge build` must succeed and `out/` must be built from the commit you deploy. The finalize step compares on-chain code with `out/`.
- Finalize from the same checkout, commit and `FOUNDRY_PROFILE` you deployed with. `build`, `git` and the artifact hashes are read at finalize time, not deploy time.

## Build settings

These live in `foundry.toml`. Every one of them changes deployed bytecode:

| Setting | Value |
|---|---|
| solc | 0.8.24 |
| optimizer / runs | on / 200 |
| via_ir | true |
| evm_version | cancun |

- **evm_version.** `cancun` is pinned explicitly and is the same value the compiler used before it was pinned. Bytecode hashes are unchanged.
  - solc 0.8.24 cannot target anything newer than `cancun`.
  - Monad runs a newer fork. Cancun bytecode is expected to run there unchanged, but this is an inference from EVM fork history and has not been tested on Monad.
  - Monad's Hardhat guide says the `osaka` target is "required" for Monad. Moving to a newer target means a solc upgrade and new bytecode, so that is a separate, deliberate change.
- **Monad execution in local tests.** Monad's Foundry docs describe `network = "monad"` (Foundry ≥ 1.8) for Monad-specific local execution. It is not enabled in the default profile, because it changes how the existing test suite executes. To try it: `forge test --network monad`.

Profiles:

- `default`: 256 fuzz runs, invariant 64 runs × depth 64.
- `ci`: 10 000 fuzz runs, invariant 512 runs × depth 128. Bytecode is identical to `default`.
  - Run it with `FOUNDRY_PROFILE=ci forge test`.

## Environment variables

| Variable | Used by | Required | Meaning |
|---|---|---|---|
| `PRIVATE_KEY` | Deploy, SetupDemo, DemoScenario | yes | Deploy: deployer key; it constructs every module and is the initial owner of `ArkRegistry` and `ArkHub`. SetupDemo: must be the current registry owner; also becomes the demo subject creator. DemoScenario: relayer. |
| `ARK_OWNER` | Deploy | no | Final owner of **both** `ArkRegistry` and `ArkHub`. Deploy calls `transferOwnership(ARK_OWNER)` on both; ARK_OWNER must then call `acceptOwnership()` on each. Defaults to the deployer (no transfer). |
| `ARK_HUB_OWNER` | — | — | Removed in ABI v1. Deploy reverts `LegacyHubOwnerVariable()` if it is set, so an old `.env` cannot silently give the hub and registry different owners. |
| `MONITOR_SIGNER_1`, `_2`, `_3` | SetupDemo | yes | Monitor signer **addresses** (never keys). Must be pairwise distinct: a signer can back at most one active source per subject. |
| `ARK_RESOLVER` | SetupDemo | no | Resolver of the demo policy (`upholdChallenge` / `dismissChallenge`). Defaults to the broadcaster; set a distinct address in real deployments because the resolver can never challenge (reusing the subject creator removes the creator's ability to challenge). |
| `ARK_REGISTRY` | SetupDemo | no | Registry address. Defaults to `deployments/<chainId>.json`. |
| `MONITOR_KEY_1`, `_2`, `_3` | DemoScenario | local only | Monitor signer keys for the smoke run. Set by `demo-local.sh` to Anvil dev keys; DemoScenario refuses any chain but 31337. |
| `MONAD_TESTNET_RPC_URL` | foundry.toml alias `monad_testnet` | testnet only | RPC endpoint. |
| `MONAD_EXPLORER_API_KEY` | foundry.toml `[etherscan]` | verification only | Explorer API key. |

- Keep these in `.env`, which is git-ignored. Never commit a key.
- Ownership of `ArkRegistry` and `ArkHub` is two-step (`transferOwnership` → `acceptOwnership`; `transferOwnership(address(0))` cancels). They are separate admins, so always give them the same owner. Only the registry owner can register schemas and policies, so run SetupDemo **before** ARK_OWNER accepts registry ownership, or run it with ARK_OWNER's key afterwards.
- `ArkEvidence` and `ArkStateEngine` have no owner.

## Local Anvil

```bash
anvil                                     # terminal 1, chain 31337 on :8545
script/deploy-local.sh                    # terminal 2: deploy + finalize + demo setup + demo finalize
script/demo-local.sh                      # optional: end-to-end smoke run (see below)
```

`script/deploy-local.sh` and `script/demo-local.sh` are the only files that contain keys: Anvil's public default dev keys (accounts 0–3), labelled as such. Both refuse any chain but 31337.

- It refuses to run unless the RPC reports chain id 31337.
- It uses account 0 as deployer, registry owner, hub owner, subject creator and resolver.
- It uses accounts 1–3 as the three monitor signers.
- It takes an optional RPC URL argument for a non-default port, e.g. `script/deploy-local.sh http://127.0.0.1:8551`.

The same steps by hand:

```bash
export PRIVATE_KEY=<anvil key 0>
forge script script/Deploy.s.sol:Deploy --rpc-url anvil --broadcast
script/finalize-manifest.sh anvil

export MONITOR_SIGNER_1=0x... MONITOR_SIGNER_2=0x... MONITOR_SIGNER_3=0x...
forge script script/SetupDemo.s.sol:SetupDemo --rpc-url anvil --broadcast
script/finalize-manifest.sh --demo anvil
```

Read back the wiring and the demo. The tuple types follow the v1 structs in [`interfaces.md`](interfaces.md); `cast` decodes a wrong tuple without complaint, so keep them in sync. The subject id is **not** `keccak256` of a string any more: it is returned by `createSubject` and recorded in the manifest.

```bash
M=deployments/31337.json
HUB=$(jq -r .contracts.ArkHub.address $M); REG=$(jq -r .contracts.ArkRegistry.address $M)
EV=$(jq -r .contracts.ArkEvidence.address $M); ENGINE=$(jq -r .contracts.ArkStateEngine.address $M)
SUBJECT=$(jq -r .demo.subjectId $M); POLICY=$(jq -r .demo.policy.policyId $M)

cast call $HUB "registry()(address)" --rpc-url anvil
cast call $HUB "evidence()(address)" --rpc-url anvil
cast call $HUB "stateEngine()(address)" --rpc-url anvil
cast call $REG "owner()(address)" --rpc-url anvil;  cast call $REG "pendingOwner()(address)" --rpc-url anvil
cast call $HUB "owner()(address)" --rpc-url anvil;  cast call $HUB "pendingOwner()(address)" --rpc-url anvil

# Subject(creator, createdAt, sourceCount, active, exists, schemaId, policyId, metadataHash)
cast call $REG "getSubject(bytes32)((address,uint64,uint8,bool,bool,bytes32,bytes32,bytes32))" $SUBJECT --rpc-url anvil
# Policy(schemaId, familyId, previousPolicyId, version, minParticipants, minAgreeing, minAgreementBps,
#        minParticipationBps, evidenceTTL, challengePeriod, resolutionTimeout, verifier, resolver, exists)
cast call $REG "getPolicy(bytes32)((bytes32,bytes32,bytes32,uint32,uint16,uint16,uint16,uint16,uint32,uint32,uint32,address,address,bool))" $POLICY --rpc-url anvil
# Source(signer, activeSince, active, exists), for monitor-1..3
for n in 1 2 3; do
  cast call $REG "getSource(bytes32,bytes32)((address,uint64,bool,bool))" $SUBJECT $(cast keccak monitor-$n) --rpc-url anvil
done
# StateRecord(currentState, version, lastTransitionAt, initialized, lastTransitionId)
cast call $ENGINE "getState(bytes32)((bytes32,uint64,uint64,bool,bytes32))" $SUBJECT --rpc-url anvil
```

### Smoke run (local Anvil only)

`script/demo-local.sh [rpc-url]` exercises Evidence → Policy → State Transition on the demo subject. It needs a node prepared by `deploy-local.sh`. The monitor reports are **simulated**: there is no real probe, and each evidence hash is a placeholder.

1. It mines one block past the newest source `activeSince`. Evidence observed at or before a source's `activeSince` (or the subject's `lastTransitionAt`) is accepted by `submitEvidence` but not counted by `proposeTransition`.
2. `DemoScenario.propose()` signs one EIP-712 evidence item per monitor with Anvil dev keys 1–3 (monitor-1 OFFLINE, monitor-2 OFFLINE, monitor-3 HEALTHY; `observedAt` = chain time, `validUntil` = `observedAt + evidenceTTL`, signer-chosen `nonce` = `observedAt`), relays all three from account 0, and proposes `OFFLINE` (2 of 3 agree, 6666 bps ≥ 6000).
3. It shows that `HEALTHY` on the same evidence reverts `InsufficientQuorum(1, 2)` (a `cast call`, nothing is sent).
4. A script cannot warp a live node, so the shell reads `challengeDeadline` from `getProposal` and advances Anvil with `cast rpc evm_increaseTime` + `cast rpc evm_mine`. Because `finalize` re-checks the evidence (requiring `validUntil >= block.timestamp`) and the finalize window is `evidenceTTL` (300 s) after the deadline, it advances to the deadline and no further — at `challengeDeadline` (120 s after propose), the 300 s demo reports are still valid.
5. `DemoScenario.finalizeProposal(proposalId)` finalizes, and the script prints the tx hashes and `getState`: `currentState = keccak256("OFFLINE")`, `version = 1`.

It runs once per deployment. Afterwards the subject is `OFFLINE`, and proposing `OFFLINE` again reverts `InvalidTargetState`. Redeploy on a fresh Anvil to run it again.

## Demo configuration (SetupDemo)

All ids are `keccak256` of the string shown. The same values are public constants on `SetupDemo`.

| Item | Value |
|---|---|
| Schema | `API_HEALTH_V1`, states `UNKNOWN` (initial), `HEALTHY`, `DEGRADED`, `OFFLINE` |
| Policy | `API_HEALTH_V1/policy/v1`, version 1 (`previousPolicyId = 0`) |
| minParticipants / minAgreeing | 2 / 2 |
| minAgreementBps | 6000 |
| minParticipationBps | 0 (disabled; when non-zero, requires `participants × 10000 ≥ activeSources × bps`) |
| evidenceTTL | 300 s (must be ≥ `challengePeriod`; also the finalization window after the challenge period) |
| challengePeriod | 120 s (minimum 60 s) |
| resolutionTimeout | 3600 s |
| verifier | none (`address(0)`) |
| resolver | `ARK_RESOLVER`, default the broadcaster (use a distinct address in real deployments; the resolver cannot challenge) |
| Subject salt | `ark-demo/api-health/status-api`; `subjectId = computeSubjectId(creator, salt) = keccak256(abi.encode(chainid, registry, creator, salt))`, recorded as `demo.subjectId` |
| Sources | `monitor-1`, `monitor-2`, `monitor-3` → `MONITOR_SIGNER_1..3` |

The parameters live in `script/ApiHealthDemo.sol`, shared by SetupDemo and DemoScenario.

Why 6000 bps: a proposal passes iff `agreeing × 10000 ≥ participants × bps`. With three monitors, 2 of 3 agreeing is 6666 bps, so 6000 passes it with margin (6667 or more would reject 2 of 3). The registry requires bps > 5000, so 1 of 2 never passes. Examples: 2 OFFLINE + 1 HEALTHY → `OFFLINE` passes, `HEALTHY` fails `InsufficientQuorum(1, 2)`; only two monitors reporting, 1 OFFLINE + 1 HEALTHY → neither passes.

- Policies are immutable. A changed policy is registered under a new id (`…/policy/v2`) with `previousPolicyId` set to v1, and the subject creator migrates the subject with `migrateSubjectPolicy`. A policy is never edited in place.
- `finalize` re-checks the evidence against the policy, so sources must keep valid evidence on-chain through finalization. The registry enforces `challengePeriod >= 60 s` and `evidenceTTL >= challengePeriod`; in the demo, `evidenceTTL` (300 s) exceeds `challengePeriod` (120 s), so reports submitted at propose time remain valid at the challenge deadline.
- The policy resolver handles disputes via `upholdChallenge` (rejects the proposal) and `dismissChallenge` (returns it to Pending), and can never call `challenge` itself. Set `ARK_RESOLVER` to an address distinct from the subject creator and source signers in real deployments so the creator keeps its ability to challenge.
- SetupDemo is not re-runnable against the same registry: the second `registerSchema` reverts `SchemaAlreadyExists`.
- SetupDemo stops early with `NotRegistryOwner(...)` if the broadcaster is not the registry owner, and with `DuplicateMonitorSigner(...)` if two monitor addresses are equal.
- The demo policy has no verifier. A policy's verifier contract must be deployed before the policy, because `registerPolicy` requires code at a non-zero verifier address.

## Monad Testnet (documented, not executed)

Chain id `10143`. Public RPC: `https://testnet-rpc.monad.xyz`. Explorers: `https://testnet.monadvision.com` and `https://testnet.monadscan.com`. Faucet: `https://testnet.monad.xyz`.

```bash
export MONAD_TESTNET_RPC_URL=https://testnet-rpc.monad.xyz
export PRIVATE_KEY=...                # funded testnet deployer, from .env, never committed

# 1. Simulate only. This writes deployments/10143.pending.json (status "simulated") and sends nothing.
forge script script/Deploy.s.sol:Deploy --rpc-url monad_testnet

# 2. Broadcast, then finalize.
forge script script/Deploy.s.sol:Deploy --rpc-url monad_testnet --broadcast --slow
script/finalize-manifest.sh monad_testnet

# 3. Optional demo setup, then record it in the manifest.
export MONITOR_SIGNER_1=0x... MONITOR_SIGNER_2=0x... MONITOR_SIGNER_3=0x...
# export ARK_RESOLVER=0x...           # recommended: distinct from deployer/creator (resolver cannot challenge)
forge script script/SetupDemo.s.sol:SetupDemo --rpc-url monad_testnet --broadcast --slow
script/finalize-manifest.sh --demo monad_testnet

# 4. Only if ARK_OWNER was set: ARK_OWNER accepts ownership of both contracts, after the demo setup.
#    Sign with ARK_OWNER's own wallet (e.g. --account <keystore> or --ledger), never PRIVATE_KEY.
REG=$(jq -r .contracts.ArkRegistry.address deployments/10143.json)
HUB=$(jq -r .contracts.ArkHub.address deployments/10143.json)
cast send $REG "acceptOwnership()" --rpc-url monad_testnet --account <ark-owner>
cast send $HUB "acceptOwnership()" --rpc-url monad_testnet --account <ark-owner>
```

The smoke run (`demo-local.sh`, `DemoScenario`) is local only and refuses to run on any chain but 31337.

Before broadcasting:

- Unverified: check Monad's current fee docs for how the gas limit is charged. If it is charged in full, `forge script`'s default 130% estimate multiplier costs more than on Ethereum. Tune it with `--gas-estimate-multiplier` if so.
- Compare the estimated cost with the deployer's balance.
- `--slow` (one transaction confirmed before the next is sent) is a standard Foundry flag. It is not something Monad's docs require.

### Verification

Untested. The `--chain`, `--verifier` and `--verifier-url` values come from Monad's Foundry verification guide. The contract paths and `--constructor-args` are standard `forge verify-contract` usage added here. Compiler settings are read from `foundry.toml`.

Sourcify (MonadVision):

```bash
M=deployments/10143.json
REG=$(jq -r .contracts.ArkRegistry.address $M); EV=$(jq -r .contracts.ArkEvidence.address $M)
ENGINE=$(jq -r .contracts.ArkStateEngine.address $M); HUB=$(jq -r .contracts.ArkHub.address $M)
OWNER=$(jq -r .deployer $M)
SOURCIFY="--chain 10143 --verifier sourcify --verifier-url https://sourcify-api-monad.blockvision.org/"

forge verify-contract $REG    src/ArkRegistry.sol:ArkRegistry       $SOURCIFY --constructor-args $(cast abi-encode "f(address)" $OWNER)
forge verify-contract $EV     src/ArkEvidence.sol:ArkEvidence       $SOURCIFY --constructor-args $(cast abi-encode "f(address)" $REG)
forge verify-contract $ENGINE src/ArkStateEngine.sol:ArkStateEngine $SOURCIFY --constructor-args $(cast abi-encode "f(address,address)" $REG $EV)
forge verify-contract $HUB    src/ArkHub.sol:ArkHub                 $SOURCIFY --constructor-args $(cast abi-encode "f(address)" $OWNER)
```

MonadScan (Etherscan v2): use the same commands with
`--chain 10143 --verifier etherscan --etherscan-api-key $MONAD_EXPLORER_API_KEY --watch`
in place of `$SOURCIFY`.

- The `[etherscan] monad_testnet` entry in `foundry.toml` points at `api-testnet.monadexplorer.com`. That URL predates Monad's current docs, which use Sourcify via BlockVision and MonadScan via Etherscan v2.
- Re-check that entry before relying on it. `--verifier etherscan` may pick up its URL instead of Etherscan v2.
- The Registry and Hub constructor argument is the **deployer**, not `ARK_OWNER`, because ownership is transferred after construction.

## The manifest

`deployments/<chainId>.json`, schema in `deployments/manifest.schema.json`. Example: `deployments/31337.example.json`.

### `status`

| Value | Meaning |
|---|---|
| `simulated` | Written by `Deploy.s.sol` to `<chainId>.pending.json` (and by `SetupDemo.s.sol` to `<chainId>.demo.pending.json`; both git-ignored). Forge runs the script before it sends anything, so this proves nothing about any chain. It is never written to `<chainId>.json`. It holds only addresses, owners and codehashes: scripts cannot read `foundry.toml` or git (`fs_permissions` is limited to `./deployments`, `ffi` is off), so finalize adds `build`, `git` and transaction data. |
| `local-anvil` | Finalized against chain 31337. Throwaway. `deployments/31337.json` is git-ignored. |
| `broadcast` | Finalized against a public chain. Finalize refuses to overwrite one unless `FORCE=1`. |

Finalize only promotes a manifest when all of these hold:

- Every receipt in `broadcast/Deploy.s.sol/<chainId>/run-latest.json` succeeded.
- Every contract was created by that run at the recorded address.
- `cast codehash` matches the simulated codehash.
- `ArkHub.registry/evidence/stateEngine`, `ArkEvidence.registry` and `ArkStateEngine.registry/evidence` read back as expected.
- `owner()` and `pendingOwner()` of both `ArkRegistry` and `ArkHub` match the manifest.

`finalize-manifest.sh --demo` only adds the `demo` section when every SetupDemo receipt succeeded, every SetupDemo transaction went to the manifest's registry, and `getSubject`, `computeSubjectId`, `getPolicy`, `getSource` and `isAuthorizedSource` read back the values SetupDemo intended.

### Fields

| Field | Meaning |
|---|---|
| `manifestVersion` | Manifest format version. `2` since ABI v1 (owners.pendingOwner, demo section). |
| `chainId` | Chain id reported by the RPC. |
| `rpcAlias` | `foundry.toml` alias used to finalize. A raw URL is recorded as `anvil` or `custom`, because URLs can contain API keys. |
| `deployer` | Address of `PRIVATE_KEY`. |
| `owners.registry` | `ArkRegistry` owner after deployment (the deployer). |
| `owners.hub` | `ArkHub` owner after deployment (the deployer). Always equal to `owners.registry`. |
| `owners.pendingOwner` | `ARK_OWNER` if a transfer was started on both contracts, else the zero address. Not the owner until it calls `acceptOwnership()`. Read `owner()` on chain for the current owner. |
| `contracts.<Name>.address` | Deployed address. |
| `contracts.<Name>.runtimeCodehash` | `EXTCODEHASH` of the deployed code, immutables included. Check it with `cast codehash <address>`. |
| `contracts.<Name>.artifactDeployedBytecodeKeccak256` | keccak256 of the compiler's `deployedBytecode`, immutables zeroed. See the note below this table. |
| `contracts.<Name>.hasImmutables` | `true` for `ArkEvidence` and `ArkStateEngine`. |
| `contracts.<Name>.deployTx` | Deploy transaction `{hash, blockNumber}`. |
| `wiring.setModulesTx` | The `setModules` transaction. |
| `build` | Compiler, optimizer, runs, viaIR and evmVersion, from `forge config --json` at finalize time. |
| `git.commit` | Commit at finalize time. |
| `git.dirty` | `true` if `src/`, `script/` or `foundry.toml` had uncommitted changes. Never broadcast with `dirty: true`. |
| `simulatedAt` | `block.timestamp` seen by the deploy script. |
| `demo.subjectId` | Subject id returned by `createSubject`. |
| `demo.subjectSalt`, `demo.subjectSaltPreimage` | Salt passed to `createSubject` and the string it hashes. |
| `demo.creator`, `demo.resolver` | Subject creator (configures sources) and policy resolver. |
| `demo.metadataHash`, `demo.subjectCreatedAt`, `demo.subjectActive` | Subject fields read back from chain. |
| `demo.schema` | Schema id, name, initial state and state names. |
| `demo.policy` | Policy id, name, `familyId`, `version`, `previousPolicyId`, `minParticipants`, `minAgreeing`, `minAgreementBps`, `minParticipationBps`, `evidenceTTL`, `challengePeriod`, `resolutionTimeout`, `verifier`, `resolver`. |
| `demo.sources.<name>` | `sourceId` (= keccak256 of the name), `signer`, `active`, `activeSince` read back from chain. |
| `demo.txs` | `registerSchema`, `registerPolicy`, `createSubject` and `configureSource[]` transactions. |
| `timestamp` | UTC finalize time. |

About `artifactDeployedBytecodeKeccak256`:

- For contracts without immutables it equals `runtimeCodehash`, and finalize enforces that.
- For contracts with immutables it identifies the build, not the instance.

Reproduce the artifact hash locally:

```bash
cast keccak $(forge inspect ArkEvidence deployedBytecode)
```

## Changing constructors

All construction lives in `Deploy._deployCore` in `script/Deploy.s.sol`. The order is fixed: the `ArkStateEngine` constructor reverts `InvalidModule()` unless `evidence.registry() == registry`. The current signatures are:

```text
ArkRegistry(address initialOwner)
ArkEvidence(address registry)
ArkStateEngine(address registry, address evidence)
ArkHub(address initialOwner)
```

If a constructor changes, update:

- `_deployCore`
- the verification commands above
- this list
