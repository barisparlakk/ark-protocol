// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IArkStateEngine {
    function initializeSubject(bytes32 subjectId) external;
    function finalize(bytes32 proposalId) external;
    function getState(bytes32 subjectId) external view returns (
        bytes32 currentState,
        uint64 version,
        uint64 updatedAt,
        bytes32 lastTransitionId,
        bool initialized
    );
}
