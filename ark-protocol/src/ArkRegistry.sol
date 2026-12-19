// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";

/// @notice Registers subjects, immutable schemas/policies, and authorized evidence sources.
contract ArkRegistry is IArkRegistry {
    struct Schema {
        bytes32 initialState;
        uint32 version;
        bool exists;
    }

    struct Source {
        address signer;
        bool active;
    }

    address public owner;
    mapping(bytes32 => Schema) private schemas;
    mapping(bytes32 => mapping(bytes32 => bool)) private allowedStates;
    mapping(bytes32 => Policy) private policies;
    mapping(bytes32 => Subject) private subjects;
    mapping(bytes32 => mapping(bytes32 => Source)) private sources;

    event SchemaRegistered(bytes32 indexed schemaId, bytes32 indexed initialState, uint32 version);
    event PolicyRegistered(bytes32 indexed policyId, bytes32 indexed schemaId, uint32 version);
    event SubjectCreated(bytes32 indexed subjectId, address indexed creator, bytes32 indexed schemaId, bytes32 policyId);
    event SourceConfigured(bytes32 indexed subjectId, bytes32 indexed sourceId, address signer, bool active);

    error Unauthorized();
    error InvalidInput();
    error AlreadyExists();
    error NotFound();

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert InvalidInput();
        owner = initialOwner;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    function registerSchema(
        bytes32 schemaId,
        bytes32[] calldata stateIds,
        bytes32 initialState_
    ) external onlyOwner {
        if (schemaId == bytes32(0) || stateIds.length == 0 || stateIds.length > 32) revert InvalidInput();
        if (schemas[schemaId].exists) revert AlreadyExists();

        bool initialFound;
        for (uint256 i; i < stateIds.length; ++i) {
            if (stateIds[i] == bytes32(0) || allowedStates[schemaId][stateIds[i]]) revert InvalidInput();
            allowedStates[schemaId][stateIds[i]] = true;
            if (stateIds[i] == initialState_) initialFound = true;
        }
        if (!initialFound) revert InvalidInput();

        schemas[schemaId] = Schema(initialState_, 1, true);
        emit SchemaRegistered(schemaId, initialState_, 1);
    }

    function registerPolicy(
        bytes32 policyId,
        bytes32 schemaId,
        uint16 minEvidence,
        uint16 minSources,
        uint16 minAgreementBps,
        uint32 evidenceTTL,
        uint32 challengePeriod,
        address verifier,
        address resolver
    ) external onlyOwner {
        if (policyId == bytes32(0) || policies[policyId].exists || !schemas[schemaId].exists) revert InvalidInput();
        if (minEvidence == 0 || minSources == 0 || minSources > minEvidence) revert InvalidInput();
        if (minAgreementBps == 0 || minAgreementBps > 10_000 || evidenceTTL == 0 || resolver == address(0)) {
            revert InvalidInput();
        }

        policies[policyId] = Policy({
            schemaId: schemaId,
            minEvidence: minEvidence,
            minSources: minSources,
            minAgreementBps: minAgreementBps,
            evidenceTTL: evidenceTTL,
            challengePeriod: challengePeriod,
            verifier: verifier,
            resolver: resolver,
            version: 1,
            exists: true
        });
        emit PolicyRegistered(policyId, schemaId, 1);
    }

    function createSubject(
        bytes32 subjectId,
        bytes32 schemaId,
        bytes32 policyId,
        bytes32 metadataHash
    ) external {
        if (subjectId == bytes32(0) || subjects[subjectId].exists) revert AlreadyExists();
        if (!schemas[schemaId].exists || !policies[policyId].exists) revert NotFound();
        if (policies[policyId].schemaId != schemaId) revert InvalidInput();

        subjects[subjectId] = Subject({
            creator: msg.sender,
            schemaId: schemaId,
            policyId: policyId,
            metadataHash: metadataHash,
            createdAt: uint64(block.timestamp),
            active: true,
            exists: true
        });
        emit SubjectCreated(subjectId, msg.sender, schemaId, policyId);
    }

    function configureSource(bytes32 subjectId, bytes32 sourceId, address signer, bool active) external {
        Subject storage subject = subjects[subjectId];
        if (!subject.exists) revert NotFound();
        if (msg.sender != subject.creator) revert Unauthorized();
        if (sourceId == bytes32(0) || signer == address(0)) revert InvalidInput();

        sources[subjectId][sourceId] = Source(signer, active);
        emit SourceConfigured(subjectId, sourceId, signer, active);
    }

    function setSubjectActive(bytes32 subjectId, bool active) external {
        Subject storage subject = subjects[subjectId];
        if (!subject.exists) revert NotFound();
        if (msg.sender != subject.creator) revert Unauthorized();
        subject.active = active;
    }

    function getSubject(bytes32 subjectId) external view returns (Subject memory) {
        return subjects[subjectId];
    }

    function getPolicy(bytes32 policyId) external view returns (Policy memory) {
        return policies[policyId];
    }

    function isValidState(bytes32 schemaId, bytes32 stateId) external view returns (bool) {
        return allowedStates[schemaId][stateId];
    }

    function initialState(bytes32 schemaId) external view returns (bytes32) {
        if (!schemas[schemaId].exists) revert NotFound();
        return schemas[schemaId].initialState;
    }

    function isAuthorizedSource(bytes32 subjectId, bytes32 sourceId, address signer) external view returns (bool) {
        Source memory source = sources[subjectId][sourceId];
        return source.active && source.signer == signer;
    }
}
