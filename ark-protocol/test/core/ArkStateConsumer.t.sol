// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkStateConsumer} from "../mocks/ArkStateConsumer.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkStateConsumerTest is ArkTestBase {
    uint64 internal constant MAX_AGE = 600;
    ArkStateConsumer internal consumer;

    function setUp() public override {
        super.setUp();
        consumer = new ArkStateConsumer(IArkStateEngine(address(engine)), subject, OFFLINE, POLICY, MAX_AGE);
    }

    function _finalizeOffline() private returns (uint64 finalizedAt) {
        bytes32 id = _proposeWithTwo(OFFLINE);
        _warp(_proposal(id).challengeDeadline);
        engine.finalize(id);
        finalizedAt = _now();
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

    function test_consumerRejectsStaleState() public {
        uint64 finalizedAt = _finalizeOffline();
        _warp(finalizedAt + MAX_AGE);
        assertEq(consumer.act(), 1); // exactly maxAge old is still fresh
        _skip(1);
        vm.expectRevert(abi.encodeWithSelector(ArkStateConsumer.StaleState.selector, finalizedAt, MAX_AGE));
        consumer.act();
    }

    function test_consumerRejectsInactiveSubject() public {
        _finalizeOffline();
        vm.prank(creator);
        registry.setSubjectActive(subject, false);
        vm.expectRevert(abi.encodeWithSelector(ArkStateConsumer.SubjectInactive.selector, subject));
        consumer.act();
    }

    function test_consumerRejectsUnpinnedPolicy() public {
        _finalizeOffline();
        bytes32 v2 = keccak256("POLICY_V2");
        IArkRegistry.PolicyConfig memory c = _config(2, 1, 6_000); // weaker quorum
        c.previousPolicyId = POLICY;
        registry.registerPolicy(v2, c);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2);
        vm.expectRevert(abi.encodeWithSelector(ArkStateConsumer.PolicyNotPinned.selector, v2, POLICY));
        consumer.act();
    }

    function test_consumerIgnoresRejectedProposal() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        engine.challenge(id, keccak256("bad"));
        vm.prank(resolver);
        engine.upholdChallenge(id);
        _skip(CHALLENGE + 1);
        (bytes32 state, uint64 version) = consumer.read();
        assertEq(state, UNKNOWN);
        assertEq(version, 0);
    }
}
