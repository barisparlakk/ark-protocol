#!/usr/bin/env bash
# LOCAL ANVIL ONLY. Deploys, finalizes the manifest, registers the demo and records it in the
# manifest, on a running anvil node. Run script/demo-local.sh afterwards for the end-to-end smoke run.
#
# Usage: script/deploy-local.sh [rpc-url]   (default http://127.0.0.1:8545)
#
# The keys below are Anvil's well-known default dev keys (mnemonic "test test ... junk").
# They are public, hold no real funds, and must never be used on any other network.
# The script refuses to run unless the RPC reports chain id 31337.
set -euo pipefail

RPC="${1:-http://127.0.0.1:8545}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CHAIN_ID="$(cast chain-id --rpc-url "$RPC")"
if [[ "$CHAIN_ID" != "31337" ]]; then
  echo "deploy-local: refusing to run against chain $CHAIN_ID; this script is for local anvil (31337) only" >&2
  exit 1
fi

# Anvil default account 0: deployer, registry owner, hub owner, demo resolver.
ANVIL_KEY_0=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
# Anvil default accounts 1-3: demo monitor signers. Only their addresses are passed on.
ANVIL_KEY_1=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
ANVIL_KEY_2=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a
ANVIL_KEY_3=0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6

export PRIVATE_KEY="$ANVIL_KEY_0"
export MONITOR_SIGNER_1="$(cast wallet address --private-key "$ANVIL_KEY_1")"
export MONITOR_SIGNER_2="$(cast wallet address --private-key "$ANVIL_KEY_2")"
export MONITOR_SIGNER_3="$(cast wallet address --private-key "$ANVIL_KEY_3")"
unset ARK_OWNER ARK_HUB_OWNER ARK_RESOLVER ARK_REGISTRY

forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC" --broadcast
script/finalize-manifest.sh "$RPC"
forge script script/SetupDemo.s.sol:SetupDemo --rpc-url "$RPC" --broadcast
script/finalize-manifest.sh --demo "$RPC"
