// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./core/ArkTestBase.sol";
import {IArkStateEngine} from "../src/interfaces/IArkStateEngine.sol";

/// @notice End-to-end smoke tests of the Evidence -> Policy -> State Transition flow.
contract ArkProtocolTest is ArkTestBase {
    function test_evidenceAndTransitionLifecycle() public {
        bytes32 proposalId = _proposeWithTwo(OFFLINE);
        assertEq(uint8(_status(proposalId)), uint8(IArkStateEngine.ProposalStatus.Pending));

        _skip(CHALLENGE + 1);
        engine.finalize(proposalId);

        IArkStateEngine.StateRecord memory state = engine.getState(subject);
        assertEq(state.currentState, OFFLINE);
        assertEq(state.version, 1);
    }

    function test_challengeAndRejectProposal() public {
        bytes32 proposalId = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        engine.challenge(proposalId, keccak256("counter-evidence"));
        vm.prank(resolver);
        engine.resolveChallenge(proposalId, true);
        assertEq(uint8(_status(proposalId)), uint8(IArkStateEngine.ProposalStatus.Rejected));
    }

    function test_insufficientEvidenceCannotTransition() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);
    }

    function test_initialStateIsAvailableBeforeInitialization() public view {
        IArkStateEngine.StateRecord memory state = engine.getState(subject);
        assertEq(state.currentState, UNKNOWN);
        assertFalse(state.initialized);
    }
}
