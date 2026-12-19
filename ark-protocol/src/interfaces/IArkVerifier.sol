// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IArkVerifier {
    function verify(
        bytes32 subjectId,
        bytes32 proposalId,
        bytes32 evidenceRoot
    ) external view returns (bool);
}
