// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IArkVerifier
/// @notice Optional policy-configured verifier. Called by the state engine via a bounded
///         `staticcall` (fixed gas, 32-byte return). Any revert, out-of-gas, or return value
///         other than ABI-encoded `true` rejects the proposal.
interface IArkVerifier {
    function verify(
        bytes32 proposalId,
        bytes32 subjectId,
        bytes32 fromState,
        bytes32 toState,
        bytes32[] calldata evidenceIds
    ) external view returns (bool);
}
