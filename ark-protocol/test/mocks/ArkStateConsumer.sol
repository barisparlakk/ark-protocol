// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

/// @notice Example downstream contract that gates behaviour on finalized ARK state only.
contract ArkStateConsumer {
    IArkStateEngine public immutable engine;
    bytes32 public immutable subjectId;
    bytes32 public immutable requiredState;

    error StateNotReached(bytes32 currentState, uint64 version);

    constructor(IArkStateEngine engine_, bytes32 subjectId_, bytes32 requiredState_) {
        engine = engine_;
        subjectId = subjectId_;
        requiredState = requiredState_;
    }

    function read() public view returns (bytes32 state, uint64 version) {
        IArkStateEngine.StateRecord memory record = engine.getState(subjectId);
        return (record.currentState, record.version);
    }

    /// @notice Succeeds only once the subject has finalized into `requiredState`.
    function act() external view returns (uint64 version) {
        bytes32 state;
        (state, version) = read();
        if (state != requiredState) revert StateNotReached(state, version);
    }
}
