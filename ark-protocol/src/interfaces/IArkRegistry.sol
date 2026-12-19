// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IArkRegistry
/// @notice External surface of the ARK registry: schemas, versioned immutable policies,
///         subjects and their authorized evidence sources.
interface IArkRegistry {
    // ------------------------------------------------------------------ structs

    /// @notice A schema is an immutable set of allowed states with an initial state.
    struct Schema {
        bytes32 initialState;
        uint8 stateCount;
        bool exists;
    }

    /// @notice Policy parameters supplied at registration.
    /// @dev `previousPolicyId == 0` starts a new policy family at version 1. Otherwise the
    ///      new policy becomes `previous.version + 1` in the same family and schema.
    struct PolicyConfig {
        bytes32 schemaId;
        bytes32 previousPolicyId;
        uint16 minParticipants;
        uint16 minAgreeing;
        uint16 minAgreementBps;
        uint16 minParticipationBps;
        uint32 evidenceTTL;
        uint32 challengePeriod;
        uint32 resolutionTimeout;
        address verifier;
        address resolver;
    }

    /// @notice A registered policy. Never mutated after registration.
    /// @param familyId Policy id of the first version in this lineage.
    /// @param minParticipants Minimum number of distinct sources with fresh evidence counted. This
    ///        absolute count is the collusion threshold when `minParticipationBps` is 0: that many
    ///        keys reporting first after a transition can carry a proposal on their own.
    /// @param minAgreeing Minimum number of distinct sources whose evidence matches the target state.
    /// @param minAgreementBps Agreeing / participants threshold in basis points, in (5000, 10000].
    /// @param minParticipationBps Participants / active sources threshold in basis points, in
    ///        [0, 10000]; 0 disables it. Lets a policy require "a share of this subject's sources
    ///        reported", independent of how many sources the subject has. Silent sources then
    ///        count against a transition (liveness cost chosen by the policy author).
    /// @param evidenceTTL Maximum `validUntil - observedAt` span for evidence, in seconds. At least
    ///        `challengePeriod`, so evidence can still be fresh when the proposal finalizes.
    /// @param challengePeriod Seconds a proposal stays challengeable before it can finalize; at
    ///        least 60.
    /// @param resolutionTimeout Seconds the resolver has to resolve a challenge; at least 60.
    /// @param verifier Optional external verifier (address(0) for none).
    /// @param resolver Address allowed to resolve challenges.
    struct Policy {
        bytes32 schemaId;
        bytes32 familyId;
        bytes32 previousPolicyId;
        uint32 version;
        uint16 minParticipants;
        uint16 minAgreeing;
        uint16 minAgreementBps;
        uint16 minParticipationBps;
        uint32 evidenceTTL;
        uint32 challengePeriod;
        uint32 resolutionTimeout;
        address verifier;
        address resolver;
        bool exists;
    }

    struct Subject {
        address creator;
        uint64 createdAt;
        uint8 sourceCount;
        bool active;
        bool exists;
        bytes32 schemaId;
        bytes32 policyId;
        bytes32 metadataHash;
    }

    /// @notice An evidence source of a subject. `activeSince` is the timestamp of the last
    ///         configuration change; evidence observed at or before it is not counted.
    struct Source {
        address signer;
        uint64 activeSince;
        bool active;
        bool exists;
    }

    /// @notice Source entry returned by `getSubjectSources`.
    struct SourceInfo {
        bytes32 sourceId;
        address signer;
        uint64 activeSince;
        bool active;
    }

    // ------------------------------------------------------------------- events

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event SchemaRegistered(bytes32 indexed schemaId, bytes32 indexed initialState, bytes32[] stateIds);
    event PolicyRegistered(
        bytes32 indexed policyId,
        bytes32 indexed familyId,
        bytes32 indexed schemaId,
        bytes32 previousPolicyId,
        uint32 version,
        Policy policy
    );
    event SubjectCreated(
        bytes32 indexed subjectId,
        address indexed creator,
        bytes32 indexed policyId,
        bytes32 schemaId,
        bytes32 salt,
        bytes32 metadataHash
    );
    event SubjectActiveSet(bytes32 indexed subjectId, bool active);
    event SubjectPolicyMigrated(bytes32 indexed subjectId, bytes32 indexed fromPolicyId, bytes32 indexed toPolicyId);
    event SourceConfigured(
        bytes32 indexed subjectId,
        bytes32 indexed sourceId,
        address indexed signer,
        address previousSigner,
        bool active,
        uint64 activeSince
    );

    // ------------------------------------------------------------------- errors

    error Unauthorized(address caller);
    error ZeroAddress();
    error InvalidSchema();
    error SchemaAlreadyExists(bytes32 schemaId);
    error SchemaNotFound(bytes32 schemaId);
    error InvalidPolicy();
    error PolicyAlreadyExists(bytes32 policyId);
    error PolicyNotFound(bytes32 policyId);
    error PolicyHasSuccessor(bytes32 policyId, bytes32 successorId);
    error SubjectAlreadyExists(bytes32 subjectId);
    error SubjectNotFound(bytes32 subjectId);
    error InvalidMigration(bytes32 fromPolicyId, bytes32 toPolicyId);
    error InvalidSource();
    error TooManySources(uint256 max);
    error SignerAlreadyBound(address signer, bytes32 sourceId);

    // ---------------------------------------------------------------- functions

    function MAX_STATES_PER_SCHEMA() external view returns (uint256);
    function MAX_SOURCES_PER_SUBJECT() external view returns (uint256);
    function MAX_DURATION() external view returns (uint256);

    function owner() external view returns (address);
    function pendingOwner() external view returns (address);
    function transferOwnership(address newOwner) external;
    function acceptOwnership() external;

    function registerSchema(bytes32 schemaId, bytes32[] calldata stateIds, bytes32 initialState_) external;
    function registerPolicy(bytes32 policyId, PolicyConfig calldata config) external;

    function createSubject(bytes32 salt, bytes32 policyId, bytes32 metadataHash) external returns (bytes32 subjectId);
    function setSubjectActive(bytes32 subjectId, bool active) external;
    function migrateSubjectPolicy(bytes32 subjectId, bytes32 newPolicyId) external;
    function configureSource(bytes32 subjectId, bytes32 sourceId, address signer, bool active) external;

    function computeSubjectId(address creator, bytes32 salt) external view returns (bytes32);
    function getSchema(bytes32 schemaId) external view returns (Schema memory);
    function getSchemaStates(bytes32 schemaId) external view returns (bytes32[] memory);
    function isValidState(bytes32 schemaId, bytes32 stateId) external view returns (bool);
    function initialState(bytes32 schemaId) external view returns (bytes32);
    function getPolicy(bytes32 policyId) external view returns (Policy memory);
    function policySuccessor(bytes32 policyId) external view returns (bytes32);
    function getSubject(bytes32 subjectId) external view returns (Subject memory);
    function getSource(bytes32 subjectId, bytes32 sourceId) external view returns (Source memory);
    function getSubjectSources(bytes32 subjectId) external view returns (SourceInfo[] memory);
    function sourceOfSigner(bytes32 subjectId, address signer) external view returns (bytes32);
    function isAuthorizedSource(bytes32 subjectId, bytes32 sourceId, address signer) external view returns (bool);
}
