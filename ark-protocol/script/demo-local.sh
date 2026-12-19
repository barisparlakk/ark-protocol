#!/usr/bin/env bash
# LOCAL ANVIL ONLY. End-to-end smoke run of the API health demo on a node prepared by
# script/deploy-local.sh: three SIMULATED monitor reports (OFFLINE, OFFLINE, HEALTHY) are signed,
# relayed and aggregated; OFFLINE is proposed, the challenge period is skipped with anvil's
# evm_increaseTime + evm_mine, and the proposal is finalized.
#
# Usage: script/demo-local.sh [rpc-url]   (default http://127.0.0.1:8545)
#
# The keys below are Anvil's well-known default dev keys (mnemonic "test test ... junk").
# They are public, hold no real funds, and must never be used on any other network.
# The script refuses to run unless the RPC reports chain id 31337. Runs once per deployment:
# afterwards the subject is OFFLINE and proposing OFFLINE again reverts InvalidTargetState.
set -euo pipefail

RPC="${1:-http://127.0.0.1:8545}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

die() { echo "demo-local: $*" >&2; exit 1; }

CHAIN_ID="$(cast chain-id --rpc-url "$RPC")"
[[ "$CHAIN_ID" == "31337" ]] || die "refusing to run against chain $CHAIN_ID; this script is for local anvil (31337) only"

M=deployments/31337.json
[[ -f "$M" ]] || die "no $M; run script/deploy-local.sh first"
[[ "$(jq 'has("demo")' "$M")" == "true" ]] || die "$M has no demo section; run script/deploy-local.sh first"
ENGINE="$(jq -r .contracts.ArkStateEngine.address "$M")"
SUBJECT="$(jq -r .demo.subjectId "$M")"

# Anvil default account 0: relayer (submits evidence, proposes, finalizes).
export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
# Anvil default accounts 1-3: the monitor signers configured by deploy-local.sh.
export MONITOR_KEY_1=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
export MONITOR_KEY_2=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a
export MONITOR_KEY_3=0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6

latest_ts() { cast block latest --field timestamp --rpc-url "$RPC"; }
advance_to() { # mine a block with timestamp >= $1
  local now delta
  now="$(latest_ts)"
  delta=$(($1 - now))
  if ((delta > 0)); then cast rpc evm_increaseTime "$delta" --rpc-url "$RPC" >/dev/null; fi
  cast rpc evm_mine --rpc-url "$RPC" >/dev/null
}

# Evidence counts only if observed strictly after each source's activeSince. Forge simulates at
# the latest block's timestamp, so mine one block past the newest activeSince first.
newest_since="$(jq '[.demo.sources[].activeSince] | max' "$M")"
advance_to $((newest_since + 1))

echo "== 1. submit 3 simulated monitor reports and propose OFFLINE"
forge script script/DemoScenario.s.sol:DemoScenario --sig "propose()" --rpc-url "$RPC" --broadcast
PROPOSE_RUN="broadcast/DemoScenario.s.sol/31337/propose-latest.json"
PROPOSAL="$(jq -r '.returns.proposalId.value' "$PROPOSE_RUN")"
[[ "$PROPOSAL" =~ ^0x[0-9a-f]{64}$ ]] || die "could not read proposalId from $PROPOSE_RUN"

echo "== 2. HEALTHY on the same evidence must fail (1 of 3 agree)"
if out="$(cast call "$ENGINE" "proposeTransition(bytes32,bytes32)(bytes32)" "$SUBJECT" "$(cast keccak HEALTHY)" --rpc-url "$RPC" 2>&1)"; then
  die "proposing HEALTHY unexpectedly succeeded: $out"
fi
echo "$out" | /usr/bin/grep -o 'InsufficientQuorum([^)]*)\|custom error [^ ]*' | head -1 || true

echo "== 3. skip the challenge period on anvil"
# Proposal tuple word 7 = challengeDeadline (see IArkStateEngine.Proposal).
raw="$(cast call "$ENGINE" "getProposal(bytes32)" "$PROPOSAL" --rpc-url "$RPC")"
deadline="$(cast to-dec "0x${raw:$((2 + 64 * 7)):64}")"
advance_to "$deadline"
echo "chain time $(latest_ts), challengeDeadline $deadline"

echo "== 4. finalize"
forge script script/DemoScenario.s.sol:DemoScenario --sig "finalizeProposal(bytes32)" "$PROPOSAL" --rpc-url "$RPC" --broadcast

FINALIZE_RUN="broadcast/DemoScenario.s.sol/31337/finalizeProposal-latest.json"
for run in "$PROPOSE_RUN" "$FINALIZE_RUN"; do
  failed="$(jq '[.receipts[] | select(.status != "0x1")] | length' "$run")"
  [[ "$failed" == "0" ]] || die "$failed receipt(s) in $run did not succeed"
done
state="$(cast call "$ENGINE" "getState(bytes32)" "$SUBJECT" --rpc-url "$RPC")"
[[ "0x${state:2:64}" == "$(cast keccak OFFLINE)" ]] || die "subject is not OFFLINE after finalize"

echo "== result"
echo "proposalId $PROPOSAL"
jq -r '.transactions[] | "\(.function)  \(.hash)"' "$PROPOSE_RUN"
jq -r '.transactions[] | "\(.function)  \(.hash)"' "$FINALIZE_RUN"
cast call "$ENGINE" "getState(bytes32)((bytes32,uint64,uint64,bool,bytes32))" "$SUBJECT" --rpc-url "$RPC"
echo "OFFLINE = $(cast keccak OFFLINE)"
