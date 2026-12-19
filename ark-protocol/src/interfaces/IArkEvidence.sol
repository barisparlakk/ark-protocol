// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IArkRegistry} from "./IArkRegistry.sol";

/// @title IArkEvidence
/// @notice External surface of the evidence module. Stores signed evidence commitments
///         (payload hash + metadata); raw payloads stay off-chain.
interface IArkEvidence {
    /// @notice On-chain evidence commitment.
    /// @dev `evidenceId = keccak256(abi.encode(digest, signer))` where `digest` is the EIP-712 digest.
    ///      Field order is chosen for storage packing (6 slots). `nonce` is the signer's sequential
    ///      nonce; it is stored as uint64 because it only ever increments by one per submission.
    struct EvidenceRecord {
        bytes32 subjectId;
        bytes32 sourceId;
        bytes32 evidenceHash;
        bytes32 outcome;
        address signer;
        uint64 observedAt;
        bool exists;
        uint64 validUntil;
        uint64 nonce;
    }

    event EvidenceSubmitted(
        bytes32 indexed evidenceId,
        bytes32 indexed subjectId,
        bytes32 indexed sourceId,
        address signer,
        bytes32 outcome,
        bytes32 evidenceHash,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    );

    error InvalidRegistry();
    error SubjectNotActive(bytes32 subjectId);
    error InvalidEvidenceHash();
    error InvalidOutcome(bytes32 outcome);
    error InvalidObservationWindow(uint64 observedAt, uint64 validUntil);
    error EvidenceTTLExceeded(uint256 span, uint256 maxTTL);
    error StaleObservation(uint64 observedAt, uint64 latestObservedAt);
    error InvalidSignatureLength(uint256 length);
    error InvalidSignatureS();
    error InvalidSignatureV(uint8 v);
    error InvalidSigner();
    error UnauthorizedSource(bytes32 sourceId, address signer);
    error InvalidNonce(address signer, uint256 expected, uint256 provided);
    error DuplicateEvidence(bytes32 evidenceId);

    function EVIDENCE_TYPEHASH() external view returns (bytes32);
    function registry() external view returns (IArkRegistry);
    function nonces(address signer) external view returns (uint256);
    function domainSeparator() external view returns (bytes32);
    function eip712Domain()
        external
        view
        returns (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        );
    function hashEvidence(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) external view returns (bytes32 digest);

    function submitEvidence(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce,
        bytes calldata signature
    ) external returns (bytes32 evidenceId);

    function getEvidence(bytes32 evidenceId) external view returns (EvidenceRecord memory);
    function latestEvidenceId(bytes32 subjectId, bytes32 sourceId) external view returns (bytes32);
    function getLatestEvidence(bytes32 subjectId, bytes32 sourceId)
        external
        view
        returns (bytes32 evidenceId, EvidenceRecord memory record);
}
