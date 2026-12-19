// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkStateConsumer} from "../mocks/ArkStateConsumer.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkStateConsumerTest is ArkTestBase {
    ArkStateConsumer internal consumer;

    function setUp() public override {
        super.setUp();
        consumer = new ArkStateConsumer(IArkStateEngine(address(engine)), subject, OFFLINE);
    }

    function test_consumerSeesStateOnlyAfterFinalization() public {
        (bytes32 state, uint64 version) = consumer.read();
        assertEq(state, UNKNOWN);
        assertEq(version, 0);
        vm.expectRevert(abi.encodeWithSelector(ArkStateConsumer.StateNotReached.selector, UNKNOWN, 0));
        consumer.act();

        bytes32 id = _proposeWithTwo(OFFLINE);
        // Pending proposal: consumer still sees the old state.
        (state, version) = consumer.read();
        assertEq(state, UNKNOWN);
        assertEq(version, 0);

        _warp(_proposal(id).challengeDeadline - 1);
        vm.expectRevert(abi.encodeWithSelector(ArkStateConsumer.StateNotReached.selector, UNKNOWN, 0));
        consumer.act();

        _skip(1);
        engine.finalize(id);
        (state, version) = consumer.read();
        assertEq(state, OFFLINE);
        assertEq(version, 1);
        assertEq(consumer.act(), 1);
    }

    function test_consumerIgnoresRejectedProposal() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        engine.challenge(id, keccak256("bad"));
        vm.prank(resolver);
        engine.resolveChallenge(id, true);
        _skip(CHALLENGE + 1);
        (bytes32 state, uint64 version) = consumer.read();
        assertEq(state, UNKNOWN);
        assertEq(version, 0);
    }
}
