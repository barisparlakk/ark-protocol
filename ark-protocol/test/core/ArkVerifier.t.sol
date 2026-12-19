// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";
import {
    ApproveVerifier,
    EvidenceCountVerifier,
    RejectVerifier,
    RevertVerifier,
    NonBoolVerifier,
    LongReturnVerifier,
    EmptyReturnVerifier,
    GasBurnerVerifier,
    ReturnBombVerifier,
    GasHungryApprover
} from "../mocks/MockVerifiers.sol";

contract ArkVerifierTest is ArkTestBase {
    uint256 private nextSalt;

    /// @dev New subject whose policy uses `verifier`; A and B report OFFLINE.
    function _ready(address verifier) private returns (bytes32 subjectId) {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.verifier = verifier;
        ++nextSalt;
        subjectId = _subjectWithPolicy(keccak256(abi.encode("PV", nextSalt)), c, bytes32(nextSalt));
        _submitFor(subjectId, keyA, SOURCE_A, OFFLINE);
        _submitFor(subjectId, keyB, SOURCE_B, OFFLINE);
    }

    function _expectRejected(address verifier) private {
        bytes32 s = _ready(verifier);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.VerifierRejected.selector, verifier));
        engine.proposeTransition(s, OFFLINE);
    }

    function test_verifier_approves() public {
        bytes32 s = _ready(address(new ApproveVerifier()));
        engine.proposeTransition(s, OFFLINE);
    }

    function test_verifier_receivesEvidenceSet() public {
        bytes32 s = _ready(address(new EvidenceCountVerifier(2)));
        engine.proposeTransition(s, OFFLINE);
        _expectRejected(address(new EvidenceCountVerifier(3)));
    }

    function test_verifier_false() public {
        _expectRejected(address(new RejectVerifier()));
    }

    function test_verifier_revert() public {
        _expectRejected(address(new RevertVerifier()));
    }

    function test_verifier_nonBool() public {
        _expectRejected(address(new NonBoolVerifier()));
    }

    function test_verifier_longReturn() public {
        _expectRejected(address(new LongReturnVerifier()));
    }

    function test_verifier_emptyReturn() public {
        _expectRejected(address(new EmptyReturnVerifier()));
    }

    function test_verifier_gasExhaustion() public {
        address v = address(new GasBurnerVerifier());
        bytes32 s = _ready(v);
        uint256 before = gasleft();
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.VerifierRejected.selector, v));
        engine.proposeTransition(s, OFFLINE);
        // The verifier cannot consume more than its fixed budget (plus engine overhead).
        assertLt(before - gasleft(), 450_000);
    }

    function test_verifier_returnBomb() public {
        address v = address(new ReturnBombVerifier());
        bytes32 s = _ready(v);
        uint256 before = gasleft();
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.VerifierRejected.selector, v));
        engine.proposeTransition(s, OFFLINE);
        assertLt(before - gasleft(), 450_000);
    }

    /// The caller cannot starve the verifier: any gas limit either gives the verifier its full
    /// budget or reverts. Sweeps gas limits around the threshold.
    function test_verifier_starvationFailsClosed() public {
        GasHungryApprover v = new GasHungryApprover(140_000);
        bytes32 s = _ready(address(v));
        bytes memory data = abi.encodeCall(IArkStateEngine.proposeTransition, (s, OFFLINE));
        bytes4 insufficient = IArkStateEngine.InsufficientGasForVerifier.selector;

        bool sawInsufficient;
        bool sawSuccess;
        for (uint256 gasLimit = 150_000; gasLimit <= 700_000; gasLimit += 2_500) {
            uint256 snap = vm.snapshotState();
            (bool ok, bytes memory ret) = address(engine).call{gas: gasLimit}(data);
            if (ok) {
                sawSuccess = true;
                bytes32 id = abi.decode(ret, (bytes32));
                assertEq(uint8(engine.getProposal(id).status), uint8(IArkStateEngine.ProposalStatus.Pending));
            } else if (ret.length >= 4 && bytes4(ret) == insufficient) {
                sawInsufficient = true;
                assertFalse(sawSuccess, "insufficient-gas after a success at lower gas");
            } else {
                // Only a plain out-of-gas (empty revert data) outside the verifier is acceptable.
                // VerifierRejected would mean the approving verifier was starved.
                assertEq(ret.length, 0, "verifier starved or unexpected revert");
            }
            vm.revertToState(snap);
        }
        assertTrue(sawInsufficient, "threshold never hit");
        assertTrue(sawSuccess, "never succeeded");
    }

    function test_verifier_insufficientGasError() public {
        bytes32 s = _ready(address(new ApproveVerifier()));
        // Find a gas limit that reaches the pre-check but not the call.
        bytes memory data = abi.encodeCall(IArkStateEngine.proposeTransition, (s, OFFLINE));
        for (uint256 gasLimit = 100_000; gasLimit <= 400_000; gasLimit += 1_000) {
            (bool ok, bytes memory ret) = address(engine).call{gas: gasLimit}(data);
            assertFalse(ok);
            if (ret.length >= 4 && bytes4(ret) == IArkStateEngine.InsufficientGasForVerifier.selector) {
                (uint256 available, uint256 required) = abi.decode(_slice(ret), (uint256, uint256));
                assertLt(available, required);
                assertEq(required, uint256(150_000 * 64) / 63 + 10_000);
                return;
            }
        }
        revert("InsufficientGasForVerifier never observed");
    }

    function _slice(bytes memory ret) private pure returns (bytes memory out) {
        out = new bytes(ret.length - 4);
        for (uint256 i; i < out.length; ++i) {
            out[i] = ret[i + 4];
        }
    }
}
