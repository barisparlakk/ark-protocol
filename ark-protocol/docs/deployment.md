# ARK Protocol — Deployment

> **Status: no Monad Testnet deployment has happened.** All scripts have been run only against a
> local Anvil node (chain 31337). The Monad Testnet commands below are written down for later and
> have not been run.

Deployment has three steps. Each one is a separate command, and each can be checked before the next:

1. **Deploy** (`script/Deploy.s.sol`): deploys `ArkRegistry`, `ArkEvidence`, `ArkStateEngine` and `ArkHub`, then calls `hub.setModules(...)`.
2. **Finalize** (`script/finalize-manifest.sh`): checks the broadcast receipts, on-chain code and hub wiring, then writes `deployments/<chainId>.json`.
3. **Demo setup** (`script/SetupDemo.s.sol`): registers the API health demo schema, policy, subject and monitor sources. Optional.

## Prerequisites

- Foundry 1.10.x (`forge`, `cast`, `anvil`). Built and tested with 1.10.1.
- `jq` and `git` on `PATH` for the finalize step.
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
| `PRIVATE_KEY` | Deploy, SetupDemo | yes | Deployer key. It becomes the `ArkRegistry` owner and the initial `ArkHub` owner. For SetupDemo it must be the registry owner. |
| `ARK_HUB_OWNER` | Deploy | no | Final hub owner. If set, hub ownership is transferred after `setModules`. Defaults to the deployer. |
| `MONITOR_SIGNER_1`, `_2`, `_3` | SetupDemo | yes | Monitor signer **addresses** (never keys). |
| `ARK_RESOLVER` | SetupDemo | no | Dispute resolver for the demo policy. Defaults to the broadcaster. |
| `ARK_REGISTRY` | SetupDemo | no | Registry address. Defaults to `deployments/<chainId>.json`. |
| `MONAD_TESTNET_RPC_URL` | foundry.toml alias `monad_testnet` | testnet only | RPC endpoint. |
| `MONAD_EXPLORER_API_KEY` | foundry.toml `[etherscan]` | verification only | Explorer API key. |

- Keep these in `.env`, which is git-ignored. Never commit a key.
- `ArkRegistry` has no ownership transfer. The deployer key stays the registry owner for good, and only the registry owner can register schemas and policies.

## Local Anvil

```bash
anvil                                     # terminal 1, chain 31337 on :8545
script/deploy-local.sh                    # terminal 2: deploy + finalize + demo setup
```

`script/deploy-local.sh` is the only file that contains keys: Anvil's public default dev keys, labelled as such.

- It refuses to run unless the RPC reports chain id 31337.
- It uses account 0 as deployer, registry owner, hub owner and resolver.
- It uses accounts 1–3 as the three monitor signers.
- It takes an optional RPC URL argument for a non-default port.

The same steps by hand:

```bash
export PRIVATE_KEY=<anvil key 0>
forge script script/Deploy.s.sol:Deploy --rpc-url anvil --broadcast
script/finalize-manifest.sh anvil

export MONITOR_SIGNER_1=0x... MONITOR_SIGNER_2=0x... MONITOR_SIGNER_3=0x...
forge script script/SetupDemo.s.sol:SetupDemo --rpc-url anvil --broadcast
```

Read back the wiring and the demo:

```bash
M=deployments/31337.json
HUB=$(jq -r .contracts.ArkHub.address $M); REG=$(jq -r .contracts.ArkRegistry.address $M)
ENGINE=$(jq -r .contracts.ArkStateEngine.address $M)

cast call $HUB "registry()(address)" --rpc-url anvil
cast call $HUB "evidence()(address)" --rpc-url anvil
cast call $HUB "stateEngine()(address)" --rpc-url anvil

SUBJECT=$(cast keccak "ark-demo/api-health/status-api")
cast call $REG "getSubject(bytes32)((address,bytes32,bytes32,bytes32,uint64,bool,bool))" $SUBJECT --rpc-url anvil
cast call $REG "isAuthorizedSource(bytes32,bytes32,address)(bool)" $SUBJECT $(cast keccak monitor-1) $MONITOR_SIGNER_1 --rpc-url anvil
cast call $ENGINE "getState(bytes32)((bytes32,uint64,uint64,bytes32,bool))" $SUBJECT --rpc-url anvil
```

## Demo configuration (SetupDemo)

All ids are `keccak256` of the string shown. The same values are public constants on `SetupDemo`.

| Item | Value |
|---|---|
| Schema | `API_HEALTH_V1`, states `UNKNOWN` (initial), `HEALTHY`, `DEGRADED`, `OFFLINE` |
| Policy | `API_HEALTH_V1/policy/v1`: minEvidence 2, minSources 2, minAgreementBps 6666 (2 of 3 agree: `2 × 10000 ≥ 3 × 6666`), evidenceTTL 300 s, challengePeriod 120 s, no external verifier |
| Subject | `ark-demo/api-health/status-api` |
| Sources | `monitor-1`, `monitor-2`, `monitor-3` → `MONITOR_SIGNER_1..3` |

- Policies are immutable. A changed policy is registered under a new id (`…/policy/v2`) and is never edited in place.
- SetupDemo is not re-runnable against the same registry: the second `registerSchema` reverts with `AlreadyExists()`.
- SetupDemo stops early with `NotRegistryOwner(...)` if the broadcaster is not the registry owner.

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

# 3. Optional demo setup.
export MONITOR_SIGNER_1=0x... MONITOR_SIGNER_2=0x... MONITOR_SIGNER_3=0x...
forge script script/SetupDemo.s.sol:SetupDemo --rpc-url monad_testnet --broadcast --slow
```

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
- The Hub constructor argument is the **deployer**, not `ARK_HUB_OWNER`, because ownership is transferred after construction.

## The manifest

`deployments/<chainId>.json`, schema in `deployments/manifest.schema.json`. Example: `deployments/31337.example.json`.

### `status`

| Value | Meaning |
|---|---|
| `simulated` | Written by `Deploy.s.sol` to `<chainId>.pending.json`. Forge runs the script before it sends anything, so this proves nothing about any chain. It is never written to `<chainId>.json`. It holds only addresses, owners and codehashes: scripts cannot read `foundry.toml` or git (`fs_permissions` is limited to `./deployments`, `ffi` is off), so finalize adds `build`, `git` and transaction data. |
| `local-anvil` | Finalized against chain 31337. Throwaway. `deployments/31337.json` is git-ignored. |
| `broadcast` | Finalized against a public chain. Finalize refuses to overwrite one unless `FORCE=1`. |

Finalize only promotes a manifest when all of these hold:

- Every receipt in `broadcast/Deploy.s.sol/<chainId>/run-latest.json` succeeded.
- Every contract was created by that run at the recorded address.
- `cast codehash` matches the simulated codehash.
- `ArkHub.registry/evidence/stateEngine/owner` read back as expected.

### Fields

| Field | Meaning |
|---|---|
| `manifestVersion` | Manifest format version. Currently `1`. |
| `chainId` | Chain id reported by the RPC. |
| `rpcAlias` | `foundry.toml` alias used to finalize. A raw URL is recorded as `anvil` or `custom`, because URLs can contain API keys. |
| `deployer` | Address of `PRIVATE_KEY`. |
| `owners.registry` | `ArkRegistry` owner. |
| `owners.hub` | Current `ArkHub` owner. |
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
| `timestamp` | UTC finalize time. |

About `artifactDeployedBytecodeKeccak256`:

- For contracts without immutables it equals `runtimeCodehash`, and finalize enforces that.
- For contracts with immutables it identifies the build, not the instance.

Reproduce the artifact hash locally:

```bash
cast keccak $(forge inspect ArkEvidence deployedBytecode)
```

## Changing constructors

All construction lives in `Deploy._deployCore` in `script/Deploy.s.sol`. The current signatures are:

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
