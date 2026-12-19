// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

/// @notice Example downstream contract that gates behaviour on finalized ARK state, following the
///         consumer checklist:
///         1. read only finalized state (`getState`), never pending proposals;
///         2. require the subject to be active;
///         3. pin the policy the consumer trusts: a migration to another policy version stops it;
///         4. require the state to be fresh: finalized at most `maxAge` seconds ago.
/// @dev The engine and registry addresses are pinned at construction (not looked up in the hub).
contract ArkStateConsumer {
    IArkStateEngine public immutable engine;
    IArkRegistry public immutable registry;
    bytes32 public immutable subjectId;
    bytes32 public immutable requiredState;
    bytes32 public immutable pinnedPolicyId;
    uint64 public immutable maxAge;

    error StateNotReached(bytes32 currentState, uint64 version);
    error SubjectInactive(bytes32 subjectId);
    error PolicyNotPinned(bytes32 currentPolicyId, bytes32 pinnedPolicyId);
    error StaleState(uint64 lastTransitionAt, uint64 maxAge);

    constructor(
        IArkStateEngine engine_,
        bytes32 subjectId_,
        bytes32 requiredState_,
        bytes32 pinnedPolicyId_,
        uint64 maxAge_
    ) {
        engine = engine_;
        registry = engine_.registry();
        subjectId = subjectId_;
        requiredState = requiredState_;
        pinnedPolicyId = pinnedPolicyId_;
        maxAge = maxAge_;
    }

    function read() public view returns (bytes32 state, uint64 version) {
        IArkStateEngine.StateRecord memory record = engine.getState(subjectId);
        return (record.currentState, record.version);
    }

    /// @notice Succeeds only while the subject is active, still governed by the pinned policy, and
    ///         finalized into `requiredState` within the last `maxAge` seconds.
    function act() external view returns (uint64 version) {
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.active) revert SubjectInactive(subjectId);
        if (subject.policyId != pinnedPolicyId) revert PolicyNotPinned(subject.policyId, pinnedPolicyId);

        IArkStateEngine.StateRecord memory record = engine.getState(subjectId);
        if (record.currentState != requiredState) revert StateNotReached(record.currentState, record.version);
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > uint256(record.lastTransitionAt) + maxAge) {
            revert StaleState(record.lastTransitionAt, maxAge);
        }
        return record.version;
    }
}
