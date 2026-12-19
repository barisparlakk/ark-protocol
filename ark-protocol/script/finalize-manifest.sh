#!/usr/bin/env bash
# Promote deployments/<chainId>.pending.json (written by Deploy.s.sol, status "simulated")
# to deployments/<chainId>.json after checking the broadcast receipts and on-chain state.
#
# Usage: script/finalize-manifest.sh <rpc-alias-or-url>
#   e.g. script/finalize-manifest.sh anvil
#        script/finalize-manifest.sh monad_testnet
#
# Env: FORCE=1 allows replacing an existing manifest with status "broadcast".
#
# Status: chain 31337 -> "local-anvil", any other chain -> "broadcast".
# A manifest only reaches either status if every deploy receipt succeeded, every address
# has the expected code, and the hub wiring reads back correctly.
set -euo pipefail

die() { echo "finalize-manifest: $*" >&2; exit 1; }

[[ $# -eq 1 ]] || die "usage: $0 <rpc-alias-or-url>"
RPC="$1"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

for bin in cast forge jq git; do command -v "$bin" >/dev/null || die "missing $bin"; done

CHAIN_ID="$(cast chain-id --rpc-url "$RPC")"
PENDING="deployments/${CHAIN_ID}.pending.json"
FINAL="deployments/${CHAIN_ID}.json"
RUN="broadcast/Deploy.s.sol/${CHAIN_ID}/run-latest.json"

[[ -f "$PENDING" ]] || die "no $PENDING; run script/Deploy.s.sol first"
[[ -f "$RUN" ]] || die "no $RUN; the deploy was not broadcast"

if [[ "$CHAIN_ID" == "31337" ]]; then
  STATUS="local-anvil"
else
  STATUS="broadcast"
fi

# Never record an RPC URL: it may carry an API key.
if [[ "$RPC" =~ ^https?:// ]]; then
  [[ "$CHAIN_ID" == "31337" ]] && RPC_ALIAS="anvil" || RPC_ALIAS="custom"
else
  RPC_ALIAS="$RPC"
fi

if [[ -f "$FINAL" ]] && [[ "$(jq -r .status "$FINAL")" == "broadcast" ]] && [[ "${FORCE:-0}" != "1" ]]; then
  die "$FINAL already records a broadcast deployment; set FORCE=1 to replace it"
fi

[[ "$(jq -r .status "$PENDING")" == "simulated" ]] || die "$PENDING is not a simulated manifest"
[[ "$(jq -r .chainId "$PENDING")" == "$CHAIN_ID" ]] || die "$PENDING chainId does not match RPC chain $CHAIN_ID"

failed="$(jq '[.receipts[] | select(.status != "0x1")] | length' "$RUN")"
[[ "$failed" == "0" ]] || die "$failed receipt(s) in $RUN did not succeed"

# Every contract in the pending manifest must have been created by this broadcast run.
CONTRACTS_JSON="{}"
for name in $(jq -r '.contracts | keys[]' "$PENDING"); do
  addr="$(jq -r --arg n "$name" '.contracts[$n].address' "$PENDING")"
  expected_codehash="$(jq -r --arg n "$name" '.contracts[$n].runtimeCodehash' "$PENDING")"

  tx_hash="$(jq -r --arg a "$addr" '
    [.transactions[] | select(.transactionType == "CREATE"
      and ((.contractAddress // "") | ascii_downcase) == ($a | ascii_downcase))][0].hash // empty' "$RUN")"
  [[ -n "$tx_hash" ]] || die "no CREATE transaction for $name at $addr in $RUN"
  block_hex="$(jq -r --arg h "$tx_hash" '[.receipts[] | select(.transactionHash == $h)][0].blockNumber // empty' "$RUN")"
  [[ -n "$block_hex" ]] || die "no receipt for $name tx $tx_hash"

  onchain_codehash="$(cast codehash "$addr" --rpc-url "$RPC")"
  [[ "$onchain_codehash" == "$expected_codehash" ]] \
    || die "$name codehash on chain ($onchain_codehash) != simulated ($expected_codehash)"

  artifact="out/${name}.sol/${name}.json"
  [[ -f "$artifact" ]] || die "missing artifact $artifact; run forge build"
  artifact_hash="$(cast keccak "$(jq -r .deployedBytecode.object "$artifact")")"
  immutables="$(jq '.deployedBytecode.immutableReferences // {} | length' "$artifact")"
  if [[ "$immutables" == "0" && "$artifact_hash" != "$onchain_codehash" ]]; then
    die "$name has no immutables but on-chain code differs from the local artifact; rebuild or check the commit"
  fi

  CONTRACTS_JSON="$(jq \
    --arg n "$name" --arg addr "$addr" --arg ch "$onchain_codehash" --arg ah "$artifact_hash" \
    --argjson imm "$immutables" --arg tx "$tx_hash" --argjson blk "$((block_hex))" \
    '.[$n] = {address: $addr, runtimeCodehash: $ch, artifactDeployedBytecodeKeccak256: $ah,
              hasImmutables: ($imm > 0), deployTx: {hash: $tx, blockNumber: $blk}}' <<<"$CONTRACTS_JSON")"
done

HUB="$(jq -r .contracts.ArkHub.address "$PENDING")"
for pair in "registry:ArkRegistry" "evidence:ArkEvidence" "stateEngine:ArkStateEngine"; do
  getter="${pair%%:*}"; name="${pair##*:}"
  want="$(jq -r --arg n "$name" '.contracts[$n].address' "$PENDING" | tr '[:upper:]' '[:lower:]')"
  got="$(cast call "$HUB" "${getter}()(address)" --rpc-url "$RPC" | tr '[:upper:]' '[:lower:]')"
  [[ "$got" == "$want" ]] || die "hub.${getter}() is $got, expected $want"
done
want_owner="$(jq -r .owners.hub "$PENDING" | tr '[:upper:]' '[:lower:]')"
got_owner="$(cast call "$HUB" "owner()(address)" --rpc-url "$RPC" | tr '[:upper:]' '[:lower:]')"
[[ "$got_owner" == "$want_owner" ]] || die "hub.owner() is $got_owner, expected $want_owner"

set_modules_tx="$(jq -r '[.transactions[] | select((.function // "") | startswith("setModules("))][0].hash // empty' "$RUN")"
[[ -n "$set_modules_tx" ]] || die "no setModules transaction in $RUN"
set_modules_block="$(jq -r --arg h "$set_modules_tx" '[.receipts[] | select(.transactionHash == $h)][0].blockNumber' "$RUN")"

BUILD_JSON="$(forge config --json | jq '{compiler: ("solc " + .solc), optimizer: .optimizer,
  optimizerRuns: .optimizer_runs, viaIR: .via_ir, evmVersion: .evm_version}')"

COMMIT="$(git rev-parse HEAD)"
if [[ -n "$(git status --porcelain -- src script foundry.toml)" ]]; then DIRTY=true; else DIRTY=false; fi
[[ "$DIRTY" == "false" ]] || echo "finalize-manifest: warning: src/, script/ or foundry.toml has uncommitted changes" >&2

jq \
  --arg status "$STATUS" --arg rpcAlias "$RPC_ALIAS" --argjson contracts "$CONTRACTS_JSON" \
  --argjson build "$BUILD_JSON" --arg commit "$COMMIT" --argjson dirty "$DIRTY" \
  --arg smTx "$set_modules_tx" --argjson smBlk "$((set_modules_block))" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{"$schema": "./manifest.schema.json", manifestVersion, status: $status, chainId, rpcAlias: $rpcAlias,
    deployer, owners, contracts: $contracts, wiring: {setModulesTx: {hash: $smTx, blockNumber: $smBlk}},
    build: $build, git: {commit: $commit, dirty: $dirty}, simulatedAt, timestamp: $ts}' \
  "$PENDING" > "$FINAL.tmp"
mv "$FINAL.tmp" "$FINAL"
rm "$PENDING"

echo "finalize-manifest: wrote $FINAL (status $STATUS, chain $CHAIN_ID)"
