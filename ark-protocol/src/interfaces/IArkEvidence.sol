// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IArkEvidence {
    struct EvidenceRecord {
        bytes32 subjectId;
        bytes32 sourceId;
        bytes32 evidenceHash;
        bytes32 outcome;
        uint64 observedAt;
        uint64 validUntil;
        address signer;
        bool exists;
    }

    function getEvidence(bytes32 evidenceId) external view returns (EvidenceRecord memory);
}
