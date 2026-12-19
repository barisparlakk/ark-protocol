// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console2} from "forge-std/console2.sol";
import {ArkTestBase} from "../core/ArkTestBase.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {GasHungryApprover} from "../mocks/MockVerifiers.sol";

/// @notice Gas benchmarks and regression bounds (+10% margin over measured baseline on ABI v1):
///         - submitEvidence (cold first write vs warm overwrite vs idempotent replay)
///         - proposeTransition (16 sources, no verifier and with 140k-gas verifier)
///         - finalize (16 sources, unchanged set vs changed set with 140k-gas verifier)
contract ArkGasTest is ArkTestBase {
    // Regression bounds = measured baseline * 1.10 (rounded up).
    // Measured on solc 0.8.24, via_ir, optimizer 200, cancun (base commit b468d54):
    //   submitEvidence (cold)                         : 229,565 -> bound 252,522
    //   submitEvidence (warm)                         : 214,787 -> bound 236,266
    //   proposeTransition (16 sources)                : 711,690 -> bound 782,859
    //   proposeTransition (16 sources + 140k verifier): 854,427 -> bound 939,870
    //   finalize (16 sources, same set)               : 539,641 -> bound 593,606
    //   finalize (16 sources, changed set + verifier) : 691,134 -> bound 760,248
    uint256 internal constant MAX_GAS_SUBMIT_COLD = 252_522;
    uint256 internal constant MAX_GAS_SUBMIT_WARM = 236_266;
    uint256 internal constant MAX_GAS_PROPOSE_16 = 782_859;
    uint256 internal constant MAX_GAS_PROPOSE_16_VERIFIER = 939_870;
    uint256 internal constant MAX_GAS_FINALIZE_16_SAME_SET = 593_606;
    uint256 internal constant MAX_GAS_FINALIZE_16_CHANGED_VERIFIER = 760_248;

    function _populateSixteenSources(bytes32 subjectId, bytes32 outcome) private {
        _submitFor(subjectId, keyA, SOURCE_A, outcome);
        _submitFor(subjectId, keyB, SOURCE_B, outcome);
        _submitFor(subjectId, keyC, SOURCE_C, outcome);
        for (uint256 i = 3; i < 16; ++i) {
            vm.prank(creator);
            registry.configureSource(subjectId, bytes32(i), vm.addr(0x1000 + i), true);
        }
        _skip(1);
        for (uint256 i = 3; i < 16; ++i) {
            _submitFor(subjectId, 0x1000 + i, bytes32(i), outcome);
        }
    }

    function test_gas_submitEvidence_cold() public {
        uint64 obs = _now();
        uint64 validUntil = obs + VALIDITY;
        bytes32 h = keccak256("gas-cold-payload");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, obs, validUntil, 1);

        uint256 beforeGas = gasleft();
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, obs, validUntil, 1, sig);
        uint256 used = beforeGas - gasleft();

        console2.log("submitEvidence (cold) gas:", used);
        assertTrue(evidence.getEvidence(id).exists);
        assertLe(used, MAX_GAS_SUBMIT_COLD);
    }

    function test_gas_submitEvidence_warm() public {
        // First submission populates latestEvidenceId[subject][SOURCE_A] and warms registry reads.
        _submit(keyA, SOURCE_A, HEALTHY);
        _skip(1);

        uint64 obs = _now();
        uint64 validUntil = obs + VALIDITY;
        bytes32 h = keccak256("gas-warm-payload");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, obs, validUntil, 2);

        uint256 beforeGas = gasleft();
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, obs, validUntil, 2, sig);
        uint256 used = beforeGas - gasleft();

        console2.log("submitEvidence (warm) gas:", used);
        assertTrue(evidence.getEvidence(id).exists);
        assertLe(used, MAX_GAS_SUBMIT_WARM);
    }

    function test_gas_proposeTransition_16Sources() public {
        _populateSixteenSources(subject, OFFLINE);

        uint256 beforeGas = gasleft();
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        uint256 used = beforeGas - gasleft();

        console2.log("proposeTransition (16 sources) gas:", used);
        assertEq(_proposal(pid).participants, 16);
        assertLe(used, MAX_GAS_PROPOSE_16);
    }

    function test_gas_proposeTransition_16Sources_withVerifier() public {
        IArkRegistry.PolicyConfig memory cfg = _config(2, 2, 6_000);
        cfg.verifier = address(new GasHungryApprover(140_000));
        bytes32 sub = _subjectWithPolicy(keccak256("GAS-PROPOSE-VERIFIER"), cfg, keccak256("gas-propose-v"));
        _populateSixteenSources(sub, OFFLINE);

        uint256 beforeGas = gasleft();
        bytes32 pid = engine.proposeTransition(sub, OFFLINE);
        uint256 used = beforeGas - gasleft();

        console2.log("proposeTransition (16 sources + 140k verifier) gas:", used);
        assertEq(_proposal(pid).participants, 16);
        assertLe(used, MAX_GAS_PROPOSE_16_VERIFIER);
    }

    function test_gas_finalize_16Sources_sameSet() public {
        _populateSixteenSources(subject, OFFLINE);
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        _skip(CHALLENGE);

        uint256 beforeGas = gasleft();
        engine.finalize(pid);
        uint256 used = beforeGas - gasleft();

        console2.log("finalize (16 sources, same set) gas:", used);
        assertEq(engine.getState(subject).version, 1);
        assertLe(used, MAX_GAS_FINALIZE_16_SAME_SET);
    }

    function test_gas_finalize_16Sources_changedSetWithVerifier() public {
        IArkRegistry.PolicyConfig memory cfg = _config(2, 2, 6_000);
        cfg.verifier = address(new GasHungryApprover(140_000));
        bytes32 sub = _subjectWithPolicy(keccak256("GAS-VERIFIER-POLICY"), cfg, keccak256("gas-verifier-sub"));

        _populateSixteenSources(sub, OFFLINE);
        bytes32 pid = engine.proposeTransition(sub, OFFLINE);
        _skip(CHALLENGE);
        // Submit one fresh observation so the finalize-time evidenceRoot differs and triggers verifier re-call.
        _submitFor(sub, keyA, SOURCE_A, OFFLINE);

        uint256 beforeGas = gasleft();
        engine.finalize(pid);
        uint256 used = beforeGas - gasleft();

        console2.log("finalize (16 sources, changed set + 140k verifier) gas:", used);
        assertEq(engine.getState(sub).version, 1);
        assertLe(used, MAX_GAS_FINALIZE_16_CHANGED_VERIFIER);
    }
}
