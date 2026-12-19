#!/usr/bin/env bash
# Promote deployments/<chainId>.pending.json (written by Deploy.s.sol, status "simulated")
# to deployments/<chainId>.json after checking the broadcast receipts and on-chain state.
#
# Usage: script/finalize-manifest.sh <rpc-alias-or-url>
#        script/finalize-manifest.sh --demo <rpc-alias-or-url>
#   e.g. script/finalize-manifest.sh anvil
#        script/finalize-manifest.sh monad_testnet
#
# Env: FORCE=1 allows replacing an existing manifest with status "broadcast".
#
# Status: chain 31337 -> "local-anvil", any other chain -> "broadcast".
# A manifest only reaches either status if every deploy receipt succeeded, every address
# has the expected code, and the module wiring and ownership read back correctly.
#
# --demo merges deployments/<chainId>.demo.pending.json (written by SetupDemo.s.sol) into the
# finalized manifest's "demo" section, after checking the SetupDemo receipts and reading the
# subject, policy and every source back from chain.
set -euo pipefail

die() { echo "finalize-manifest: $*" >&2; exit 1; }

MODE=core
if [[ "${1:-}" == "--demo" ]]; then MODE=demo; shift; fi
[[ $# -eq 1 ]] || die "usage: $0 [--demo] <rpc-alias-or-url>"
RPC="$1"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

for bin in cast forge jq git; do command -v "$bin" >/dev/null || die "missing $bin"; done

CHAIN_ID="$(cast chain-id --rpc-url "$RPC")"

lc() { tr '[:upper:]' '[:lower:]'; }
# 32-byte word $2 (0-based) of the hex blob $1, as 0x-prefixed hex.
word() { local h="${1#0x}"; echo "0x${h:$((64 * $2)):64}"; }
word_addr() { local w; w="$(word "$1" "$2")"; echo "0x${w:26:40}"; }
word_uint() { cast to-dec "$(word "$1" "$2")"; }
word_bool() { [[ "$(word_uint "$1" "$2")" == "1" ]] && echo true || echo false; }
call() { cast call "$1" "$2" "${@:3}" --rpc-url "$RPC"; }
tx_block() { # <run.json> <tx hash> -> decimal block number of a successful receipt
  local hex
  hex="$(jq -r --arg h "$2" '[.receipts[] | select(.transactionHash == $h and .status == "0x1")][0].blockNumber // empty' "$1")"
  [[ -n "$hex" ]] || die "no successful receipt for $2 in $1"
  echo "$((hex))"
}

if [[ "$MODE" == "demo" ]]; then
  FINAL="deployments/${CHAIN_ID}.json"
  DEMO_PENDING="deployments/${CHAIN_ID}.demo.pending.json"
  DEMO_RUN="broadcast/SetupDemo.s.sol/${CHAIN_ID}/run-latest.json"
  [[ -f "$FINAL" ]] || die "no $FINAL; finalize the core deployment first"
  [[ -f "$DEMO_PENDING" ]] || die "no $DEMO_PENDING; run script/SetupDemo.s.sol first"
  [[ -f "$DEMO_RUN" ]] || die "no $DEMO_RUN; the demo setup was not broadcast"
  [[ "$(jq -r .status "$DEMO_PENDING")" == "simulated" ]] || die "$DEMO_PENDING is not a simulated demo manifest"
  [[ "$(jq -r .chainId "$DEMO_PENDING")" == "$CHAIN_ID" ]] || die "$DEMO_PENDING chainId does not match RPC chain $CHAIN_ID"
  if [[ "$(jq -r .status "$FINAL")" == "broadcast" ]] && [[ "$(jq 'has("demo")' "$FINAL")" == "true" ]] \
    && [[ "${FORCE:-0}" != "1" ]]; then
    die "$FINAL already records a broadcast demo; set FORCE=1 to replace it"
  fi

  REG="$(jq -r .contracts.ArkRegistry.address "$FINAL")"
  [[ "$(jq -r .registry "$DEMO_PENDING" | lc)" == "$(lc <<<"$REG")" ]] || die "demo registry is not the manifest's ArkRegistry"

  failed="$(jq '[.receipts[] | select(.status != "0x1")] | length' "$DEMO_RUN")"
  [[ "$failed" == "0" ]] || die "$failed receipt(s) in $DEMO_RUN did not succeed"
  for tx in $(jq -r '.transactions[].hash' "$DEMO_RUN"); do
    to="$(jq -r --arg h "$tx" '[.transactions[] | select(.hash == $h)][0].transaction.to // empty' "$DEMO_RUN" | lc)"
    [[ "$to" == "$(lc <<<"$REG")" ]] || die "SetupDemo tx $tx was not sent to the registry"
  done
  fn_tx() { jq -r --arg f "$1" '[.transactions[] | select((.function // "") | startswith($f + "("))] | map(.hash) | .[]' "$DEMO_RUN"; }
  SCHEMA_TX="$(fn_tx registerSchema)"; POLICY_TX="$(fn_tx registerPolicy)"; SUBJECT_TX="$(fn_tx createSubject)"
  [[ -n "$SCHEMA_TX" && -n "$POLICY_TX" && -n "$SUBJECT_TX" ]] || die "SetupDemo run is missing a registerSchema/registerPolicy/createSubject tx"
  SOURCE_TXS=()
  while IFS= read -r t; do SOURCE_TXS+=("$t"); done < <(fn_tx configureSource)
  [[ "${#SOURCE_TXS[@]}" == "3" ]] || die "expected 3 configureSource txs, found ${#SOURCE_TXS[@]}"

  SUBJECT_ID="$(jq -r .subjectId "$DEMO_PENDING")"
  POLICY_ID="$(jq -r .policy.policyId "$DEMO_PENDING")"
  CREATOR="$(jq -r .creator "$DEMO_PENDING" | lc)"

  # Subject(address creator, uint64 createdAt, uint8 sourceCount, bool active, bool exists,
  #         bytes32 schemaId, bytes32 policyId, bytes32 metadataHash)
  subj="$(call "$REG" "getSubject(bytes32)" "$SUBJECT_ID")"
  [[ "$(word_bool "$subj" 4)" == "true" ]] || die "subject $SUBJECT_ID does not exist on chain"
  [[ "$(word_addr "$subj" 0)" == "$CREATOR" ]] || die "subject creator mismatch"
  [[ "$(word_uint "$subj" 2)" == "3" ]] || die "subject sourceCount is not 3"
  [[ "$(word "$subj" 5)" == "$(jq -r .schema.schemaId "$DEMO_PENDING")" ]] || die "subject schemaId mismatch"
  [[ "$(word "$subj" 6)" == "$POLICY_ID" ]] || die "subject policyId mismatch"
  [[ "$(word "$subj" 7)" == "$(jq -r .metadataHash "$DEMO_PENDING")" ]] || die "subject metadataHash mismatch"
  computed="$(call "$REG" "computeSubjectId(address,bytes32)(bytes32)" "$CREATOR" "$(jq -r .subjectSalt "$DEMO_PENDING")")"
  [[ "$computed" == "$SUBJECT_ID" ]] || die "computeSubjectId(creator, salt) is $computed, expected $SUBJECT_ID"
  SUBJECT_CREATED_AT="$(word_uint "$subj" 1)"
  SUBJECT_ACTIVE="$(word_bool "$subj" 3)"

  # Policy(bytes32 schemaId, bytes32 familyId, bytes32 previousPolicyId, uint32 version,
  #        uint16 minParticipants, uint16 minAgreeing, uint16 minAgreementBps, uint16 minParticipationBps,
  #        uint32 evidenceTTL, uint32 challengePeriod, uint32 resolutionTimeout, address verifier,
  #        address resolver, bool exists)
  pol="$(call "$REG" "getPolicy(bytes32)" "$POLICY_ID")"
  [[ "$(word_bool "$pol" 13)" == "true" ]] || die "policy $POLICY_ID does not exist on chain"
  [[ "$(word "$pol" 0)" == "$(jq -r .schema.schemaId "$DEMO_PENDING")" ]] || die "policy schemaId mismatch"
  [[ "$(word "$pol" 2)" == "$(jq -r .policy.previousPolicyId "$DEMO_PENDING")" ]] || die "policy previousPolicyId mismatch"
  i=4
  for f in minParticipants minAgreeing minAgreementBps minParticipationBps evidenceTTL challengePeriod resolutionTimeout; do
    [[ "$(word_uint "$pol" $i)" == "$(jq -r --arg f "$f" '.policy[$f]' "$DEMO_PENDING")" ]] || die "policy $f mismatch"
    i=$((i + 1))
  done
  [[ "$(word_addr "$pol" 11)" == "$(jq -r .policy.verifier "$DEMO_PENDING" | lc)" ]] || die "policy verifier mismatch"
  [[ "$(word_addr "$pol" 12)" == "$(jq -r .policy.resolver "$DEMO_PENDING" | lc)" ]] || die "policy resolver mismatch"
  POLICY_FAMILY="$(word "$pol" 1)"
  POLICY_VERSION="$(word_uint "$pol" 3)"

  # Source(address signer, uint64 activeSince, bool active, bool exists)
  SOURCES_JSON="{}"
  for name in $(jq -r '.sources | keys[]' "$DEMO_PENDING"); do
    sid="$(jq -r --arg n "$name" '.sources[$n].sourceId' "$DEMO_PENDING")"
    signer="$(jq -r --arg n "$name" '.sources[$n].signer' "$DEMO_PENDING")"
    [[ "$(cast keccak "$name")" == "$sid" ]] || die "sourceId of $name is not keccak256(\"$name\")"
    src="$(call "$REG" "getSource(bytes32,bytes32)" "$SUBJECT_ID" "$sid")"
    [[ "$(word_bool "$src" 3)" == "true" && "$(word_bool "$src" 2)" == "true" ]] || die "source $name is not active on chain"
    [[ "$(word_addr "$src" 0)" == "$(lc <<<"$signer")" ]] || die "source $name signer mismatch"
    [[ "$(call "$REG" "isAuthorizedSource(bytes32,bytes32,address)(bool)" "$SUBJECT_ID" "$sid" "$signer")" == "true" ]] \
      || die "source $name is not authorized for its signer"
    SOURCES_JSON="$(jq --arg n "$name" --arg sid "$sid" --arg s "$signer" --argjson since "$(word_uint "$src" 1)" \
      '.[$n] = {sourceId: $sid, signer: $s, active: true, activeSince: $since}' <<<"$SOURCES_JSON")"
  done

  txobj() { jq -n --arg h "$1" --argjson b "$(tx_block "$DEMO_RUN" "$1")" '{hash: $h, blockNumber: $b}'; }
  SRC_TXS_JSON="[]"
  for t in "${SOURCE_TXS[@]}"; do SRC_TXS_JSON="$(jq --argjson o "$(txobj "$t")" '. + [$o]' <<<"$SRC_TXS_JSON")"; done

  jq --slurpfile p "$DEMO_PENDING" --argjson sources "$SOURCES_JSON" \
    --argjson createdAt "$SUBJECT_CREATED_AT" --argjson active "$SUBJECT_ACTIVE" \
    --arg family "$POLICY_FAMILY" --argjson version "$POLICY_VERSION" \
    --argjson schemaTx "$(txobj "$SCHEMA_TX")" --argjson policyTx "$(txobj "$POLICY_TX")" \
    --argjson subjectTx "$(txobj "$SUBJECT_TX")" --argjson sourceTxs "$SRC_TXS_JSON" \
    '.demo = ($p[0] | {subjectId, subjectSalt, subjectSaltPreimage, creator, resolver, metadataHash,
        subjectCreatedAt: $createdAt, subjectActive: $active, schema,
        policy: (.policy + {familyId: $family, version: $version}),
        sources: $sources,
        txs: {registerSchema: $schemaTx, registerPolicy: $policyTx, createSubject: $subjectTx,
              configureSource: $sourceTxs}})' \
    "$FINAL" > "$FINAL.tmp"
  mv "$FINAL.tmp" "$FINAL"
  rm "$DEMO_PENDING"
  echo "finalize-manifest: merged demo (subject $SUBJECT_ID) into $FINAL"
  exit 0
fi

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

addr_of() { jq -r --arg n "$1" '.contracts[$n].address' "$PENDING" | lc; }
HUB="$(addr_of ArkHub)"; REG="$(addr_of ArkRegistry)"; EV="$(addr_of ArkEvidence)"; ENGINE="$(addr_of ArkStateEngine)"
check_getter() { # <contract> <getter> <expected address> <label>
  local got; got="$(call "$1" "$2()(address)" | lc)"
  [[ "$got" == "$3" ]] || die "$4.$2() is $got, expected $3"
}
check_getter "$HUB" registry "$REG" hub
check_getter "$HUB" evidence "$EV" hub
check_getter "$HUB" stateEngine "$ENGINE" hub
check_getter "$EV" registry "$REG" evidence
check_getter "$ENGINE" registry "$REG" stateEngine
check_getter "$ENGINE" evidence "$EV" stateEngine

# Hub and registry must share one owner; a pending transfer (ARK_OWNER) must target both.
want_owner="$(jq -r .owners.registry "$PENDING" | lc)"
[[ "$(jq -r .owners.hub "$PENDING" | lc)" == "$want_owner" ]] || die "$PENDING records different hub and registry owners"
want_pending="$(jq -r .owners.pendingOwner "$PENDING" | lc)"
check_getter "$REG" owner "$want_owner" registry
check_getter "$HUB" owner "$want_owner" hub
check_getter "$REG" pendingOwner "$want_pending" registry
check_getter "$HUB" pendingOwner "$want_pending" hub

set_modules_tx="$(jq -r '[.transactions[] | select((.function // "") | startswith("setModules("))][0].hash // empty' "$RUN")"
[[ -n "$set_modules_tx" ]] || die "no setModules transaction in $RUN"
set_modules_block="$(tx_block "$RUN" "$set_modules_tx")"

BUILD_JSON="$(forge config --json | jq '{compiler: ("solc " + .solc), optimizer: .optimizer,
  optimizerRuns: .optimizer_runs, viaIR: .via_ir, evmVersion: .evm_version}')"

COMMIT="$(git rev-parse HEAD)"
if [[ -n "$(git status --porcelain -- src script foundry.toml)" ]]; then DIRTY=true; else DIRTY=false; fi
[[ "$DIRTY" == "false" ]] || echo "finalize-manifest: warning: src/, script/ or foundry.toml has uncommitted changes" >&2

jq \
  --arg status "$STATUS" --arg rpcAlias "$RPC_ALIAS" --argjson contracts "$CONTRACTS_JSON" \
  --argjson build "$BUILD_JSON" --arg commit "$COMMIT" --argjson dirty "$DIRTY" \
  --arg smTx "$set_modules_tx" --argjson smBlk "$set_modules_block" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{"$schema": "./manifest.schema.json", manifestVersion, status: $status, chainId, rpcAlias: $rpcAlias,
    deployer, owners, contracts: $contracts, wiring: {setModulesTx: {hash: $smTx, blockNumber: $smBlk}},
    build: $build, git: {commit: $commit, dirty: $dirty}, simulatedAt, timestamp: $ts}' \
  "$PENDING" > "$FINAL.tmp"
mv "$FINAL.tmp" "$FINAL"
rm "$PENDING"

echo "finalize-manifest: wrote $FINAL (status $STATUS, chain $CHAIN_ID)"
