// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {IArkRegistry} from "../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../src/interfaces/IArkStateEngine.sol";
import {ApiHealthDemo as D} from "./ApiHealthDemo.sol";

/// @notice LOCAL ANVIL ONLY. End-to-end smoke run of the API health demo:
///         evidence -> policy -> state transition.
/// @dev The monitor reports are SIMULATED: there is no real probe. Each monitor key signs an
///      EIP-712 evidence item over a placeholder payload hash; account 0 relays it on-chain.
///        monitor-1  OFFLINE
///        monitor-2  OFFLINE
///        monitor-3  HEALTHY
///      With the demo policy (2 / 2 / 6000 bps) OFFLINE passes (2 of 3, 6666 bps) and HEALTHY would
///      fail with InsufficientQuorum(1, 2).
///
///      Two entry points, because a live node cannot be warped from a script:
///        propose()               submit the three reports and propose OFFLINE
///        finalizeProposal(bytes32) finalize once the challenge period has passed
///      `script/demo-local.sh` runs both and advances anvil time in between with
///      `cast rpc evm_increaseTime` + `cast rpc evm_mine`.
///
///      Env:
///        PRIVATE_KEY          relayer key (any funded account; anvil account 0 in demo-local.sh).
///        MONITOR_KEY_1..3     monitor signer keys (anvil dev accounts 1-3 in demo-local.sh).
///      Reads `deployments/31337.json` (contracts + demo section, see finalize-manifest.sh --demo).
///
///      Runs once per demo subject: after it, the subject is OFFLINE and a second propose()
///      reverts with InvalidTargetState(OFFLINE).
contract DemoScenario is Script {
    error NotLocalAnvil(uint256 chainId);
    error MonitorKeyMismatch(bytes32 sourceId, address expected, address fromKey);
    error SourceNotActive(bytes32 sourceId);
    error TooEarly(uint256 nowTs, uint256 mustBeAfter);
    error UnexpectedProposal(bytes32 proposalId);
    error UnexpectedState(bytes32 state);

    struct Ctx {
        IArkRegistry registry;
        IArkEvidence evidence;
        IArkStateEngine engine;
        bytes32 subjectId;
    }

    function propose() external returns (bytes32 proposalId) {
        Ctx memory c = _ctx();
        uint256 relayerKey = vm.envUint("PRIVATE_KEY");
        uint256[3] memory monitorKeys =
            [vm.envUint("MONITOR_KEY_1"), vm.envUint("MONITOR_KEY_2"), vm.envUint("MONITOR_KEY_3")];
        bytes32[3] memory outcomes = [D.OFFLINE, D.OFFLINE, D.HEALTHY]; // simulated monitor verdicts
        bytes32[3] memory sourceIds = D.sourceIds();

        IArkRegistry.Policy memory policy = c.registry.getPolicy(c.registry.getSubject(c.subjectId).policyId);
        IArkStateEngine.StateRecord memory state = c.engine.getState(c.subjectId);

        // Evidence is only counted if observed strictly after the source's activeSince and the
        // subject's last transition. Fail here with a clear error instead of InsufficientParticipation.
        uint64 observedAt = uint64(block.timestamp);
        if (observedAt <= state.lastTransitionAt) revert TooEarly(observedAt, state.lastTransitionAt);
        for (uint256 i; i < 3; ++i) {
            IArkRegistry.Source memory src = c.registry.getSource(c.subjectId, sourceIds[i]);
            if (!src.active) revert SourceNotActive(sourceIds[i]);
            address fromKey = vm.addr(monitorKeys[i]);
            if (src.signer != fromKey) revert MonitorKeyMismatch(sourceIds[i], src.signer, fromKey);
            if (observedAt <= src.activeSince) revert TooEarly(observedAt, src.activeSince);
        }
        uint64 validUntil = observedAt + policy.evidenceTTL;

        // Sign off-chain (no transaction): one EIP-712 signature per monitor.
        bytes[3] memory sigs;
        bytes32[3] memory payloadHashes;
        uint256[3] memory nonces;
        for (uint256 i; i < 3; ++i) {
            // Signer-chosen, no on-chain ordering: the observation time keeps every report distinct.
            nonces[i] = observedAt;
            // Placeholder for the hash of the off-chain probe report. SIMULATED.
            payloadHashes[i] =
                keccak256(abi.encode("ark-demo SIMULATED probe report", sourceIds[i], outcomes[i], observedAt));
            bytes32 digest = c.evidence
                .hashEvidence(
                    c.subjectId, sourceIds[i], payloadHashes[i], outcomes[i], observedAt, validUntil, nonces[i]
                );
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(monitorKeys[i], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }

        vm.startBroadcast(relayerKey);
        for (uint256 i; i < 3; ++i) {
            bytes32 evidenceId = c.evidence
                .submitEvidence(
                    c.subjectId, sourceIds[i], payloadHashes[i], outcomes[i], observedAt, validUntil, nonces[i], sigs[i]
                );
            console2.log("evidence   ", vm.toString(evidenceId));
        }
        proposalId = c.engine.proposeTransition(c.subjectId, D.OFFLINE);
        vm.stopBroadcast();

        IArkStateEngine.Proposal memory p = c.engine.getProposal(proposalId);
        if (p.status != IArkStateEngine.ProposalStatus.Pending || p.toState != D.OFFLINE) {
            revert UnexpectedProposal(proposalId);
        }
        console2.log("subjectId  ", vm.toString(c.subjectId));
        console2.log("proposalId ", vm.toString(proposalId));
        console2.log("agreeing / participants", p.agreeing, p.participants);
        console2.log("challengeDeadline", p.challengeDeadline);
        console2.log("expiresAt        ", p.expiresAt);
    }

    function finalizeProposal(bytes32 proposalId) external {
        Ctx memory c = _ctx();
        uint256 relayerKey = vm.envUint("PRIVATE_KEY");
        IArkStateEngine.Proposal memory p = c.engine.getProposal(proposalId);
        if (p.subjectId != c.subjectId || p.status != IArkStateEngine.ProposalStatus.Pending) {
            revert UnexpectedProposal(proposalId);
        }
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < p.challengeDeadline) revert TooEarly(block.timestamp, p.challengeDeadline - 1);

        vm.startBroadcast(relayerKey);
        c.engine.finalize(proposalId);
        vm.stopBroadcast();

        IArkStateEngine.StateRecord memory state = c.engine.getState(c.subjectId);
        if (state.currentState != p.toState) revert UnexpectedState(state.currentState);
        console2.log("currentState ", vm.toString(state.currentState));
        console2.log("version      ", state.version);
        console2.log("lastTransitionAt", state.lastTransitionAt);
    }

    function _ctx() internal view returns (Ctx memory c) {
        if (block.chainid != 31337) revert NotLocalAnvil(block.chainid);
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/31337.json"));
        c.registry = IArkRegistry(vm.parseJsonAddress(json, ".contracts.ArkRegistry.address"));
        c.evidence = IArkEvidence(vm.parseJsonAddress(json, ".contracts.ArkEvidence.address"));
        c.engine = IArkStateEngine(vm.parseJsonAddress(json, ".contracts.ArkStateEngine.address"));
        c.subjectId = vm.parseJsonBytes32(json, ".demo.subjectId");
    }
}
