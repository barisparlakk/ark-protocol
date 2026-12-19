// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IArkRegistry {
    struct Policy {
        bytes32 schemaId;
        uint16 minEvidence;
        uint16 minSources;
        uint16 minAgreementBps;
        uint32 evidenceTTL;
        uint32 challengePeriod;
        address verifier;
        address resolver;
        uint32 version;
        bool exists;
    }

    struct Subject {
        address creator;
        bytes32 schemaId;
        bytes32 policyId;
        bytes32 metadataHash;
        uint64 createdAt;
        bool active;
        bool exists;
    }

    function getSubject(bytes32 subjectId) external view returns (Subject memory);
    function getPolicy(bytes32 policyId) external view returns (Policy memory);
    function isValidState(bytes32 schemaId, bytes32 stateId) external view returns (bool);
    function initialState(bytes32 schemaId) external view returns (bytes32);
    function isAuthorizedSource(bytes32 subjectId, bytes32 sourceId, address signer) external view returns (bool);
}
