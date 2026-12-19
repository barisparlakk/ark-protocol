// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";

/// @title ArkRegistry
/// @notice Registers immutable schemas, versioned immutable policies, subjects and their
///         authorized evidence sources.
/// @dev Trust model:
///      - The registry owner curates schemas and policies (owner-only registration).
///      - Subject creation is permissionless. `subjectId` is derived from the creator and a salt,
///        so ids cannot be squatted or front-run.
///      - The subject creator administers its own subject: sources, activation, policy migration.
///      All loops are bounded by `MAX_STATES_PER_SCHEMA` and `MAX_SOURCES_PER_SUBJECT`.
contract ArkRegistry is IArkRegistry {
    uint256 public constant MAX_STATES_PER_SCHEMA = 32;
    uint256 public constant MAX_SOURCES_PER_SUBJECT = 16;
    uint256 public constant MAX_DURATION = 30 days;
    /// @dev Lower bound for `challengePeriod` and `resolutionTimeout`: stakeholders and resolvers
    ///      need time to observe and react.
    uint256 private constant _MIN_WINDOW = 60;

    address public owner;
    address public pendingOwner;

    mapping(bytes32 schemaId => Schema) private _schemas;
    mapping(bytes32 schemaId => bytes32[]) private _schemaStates;
    mapping(bytes32 schemaId => mapping(bytes32 stateId => bool)) private _allowedStates;
    mapping(bytes32 policyId => Policy) private _policies;
    mapping(bytes32 policyId => bytes32 successorId) private _successors;
    mapping(bytes32 subjectId => Subject) private _subjects;
    mapping(bytes32 subjectId => mapping(bytes32 sourceId => Source)) private _sources;
    mapping(bytes32 subjectId => bytes32[]) private _sourceIds;
    /// @dev Active signer -> sourceId binding per subject. Enforces one active source per signer.
    mapping(bytes32 subjectId => mapping(address signer => bytes32 sourceId)) private _signerSource;

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized(msg.sender);
        _;
    }

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    // -------------------------------------------------------------- ownership

    /// @notice Starts a two-step ownership transfer. `newOwner` must call `acceptOwnership`.
    ///         Passing address(0) cancels a pending transfer.
    // address(0) intentionally cancels a pending transfer.
    // forge-lint: disable-next-item(missing-zero-check)
    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert Unauthorized(msg.sender);
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    // ---------------------------------------------------------------- schemas

    function registerSchema(bytes32 schemaId, bytes32[] calldata stateIds, bytes32 initialState_) external onlyOwner {
        uint256 count = stateIds.length;
        if (schemaId == bytes32(0) || count == 0 || count > MAX_STATES_PER_SCHEMA) revert InvalidSchema();
        if (_schemas[schemaId].exists) revert SchemaAlreadyExists(schemaId);

        bool initialFound = false;
        for (uint256 i; i < count; ++i) {
            bytes32 stateId = stateIds[i];
            // All-or-nothing validation of owner input; bounded by MAX_STATES_PER_SCHEMA.
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (stateId == bytes32(0) || _allowedStates[schemaId][stateId]) revert InvalidSchema();
            _allowedStates[schemaId][stateId] = true;
            _schemaStates[schemaId].push(stateId);
            if (stateId == initialState_) initialFound = true;
        }
        if (!initialFound) revert InvalidSchema();

        // forge-lint: disable-next-line(unsafe-typecast)
        _schemas[schemaId] = Schema({initialState: initialState_, stateCount: uint8(count), exists: true}); // count <= 32
        emit SchemaRegistered(schemaId, initialState_, stateIds);
    }

    // --------------------------------------------------------------- policies

    /// @notice Registers an immutable policy. Policies are never edited: a change is a new policy
    ///         whose `previousPolicyId` points at the version it replaces. Each policy can have at
    ///         most one successor, so a family is a linear version chain.
    function registerPolicy(bytes32 policyId, PolicyConfig calldata config) external onlyOwner {
        if (policyId == bytes32(0)) revert InvalidPolicy();
        if (_policies[policyId].exists) revert PolicyAlreadyExists(policyId);
        if (!_schemas[config.schemaId].exists) revert SchemaNotFound(config.schemaId);
        _validatePolicyConfig(config);

        bytes32 familyId = policyId;
        uint32 version = 1;
        if (config.previousPolicyId != bytes32(0)) {
            Policy storage previous = _policies[config.previousPolicyId];
            if (!previous.exists) revert PolicyNotFound(config.previousPolicyId);
            if (previous.schemaId != config.schemaId) revert InvalidPolicy();
            bytes32 successor = _successors[config.previousPolicyId];
            if (successor != bytes32(0)) revert PolicyHasSuccessor(config.previousPolicyId, successor);
            familyId = previous.familyId;
            version = previous.version + 1;
            _successors[config.previousPolicyId] = policyId;
        }

        Policy memory policy = Policy({
            schemaId: config.schemaId,
            familyId: familyId,
            previousPolicyId: config.previousPolicyId,
            version: version,
            minParticipants: config.minParticipants,
            minAgreeing: config.minAgreeing,
            minAgreementBps: config.minAgreementBps,
            minParticipationBps: config.minParticipationBps,
            evidenceTTL: config.evidenceTTL,
            challengePeriod: config.challengePeriod,
            resolutionTimeout: config.resolutionTimeout,
            verifier: config.verifier,
            resolver: config.resolver,
            exists: true
        });
        _policies[policyId] = policy;
        emit PolicyRegistered(policyId, familyId, config.schemaId, config.previousPolicyId, version, policy);
    }

    function _validatePolicyConfig(PolicyConfig calldata config) private view {
        if (config.minParticipants == 0 || config.minParticipants > MAX_SOURCES_PER_SUBJECT) revert InvalidPolicy();
        if (config.minAgreeing == 0 || config.minAgreeing > config.minParticipants) revert InvalidPolicy();
        // Strict majority: at most one target state can satisfy the agreement rule at a time.
        if (config.minAgreementBps <= 5_000 || config.minAgreementBps > 10_000) revert InvalidPolicy();
        if (config.minParticipationBps > 10_000) revert InvalidPolicy();
        if (config.challengePeriod < _MIN_WINDOW || config.challengePeriod > MAX_DURATION) {
            revert InvalidPolicy();
        }
        // Finalize re-checks the evidence, so it must be able to outlive the challenge window.
        if (config.evidenceTTL < config.challengePeriod || config.evidenceTTL > MAX_DURATION) revert InvalidPolicy();
        if (config.resolutionTimeout < _MIN_WINDOW || config.resolutionTimeout > MAX_DURATION) revert InvalidPolicy();
        if (config.resolver == address(0)) revert ZeroAddress();
        if (config.verifier != address(0) && config.verifier.code.length == 0) revert InvalidPolicy();
    }

    // --------------------------------------------------------------- subjects

    /// @notice Creates a subject owned by `msg.sender`. The schema is taken from the policy.
    function createSubject(bytes32 salt, bytes32 policyId, bytes32 metadataHash) external returns (bytes32 subjectId) {
        Policy storage policy = _policies[policyId];
        if (!policy.exists) revert PolicyNotFound(policyId);

        subjectId = computeSubjectId(msg.sender, salt);
        if (_subjects[subjectId].exists) revert SubjectAlreadyExists(subjectId);

        bytes32 schemaId = policy.schemaId;
        _subjects[subjectId] = Subject({
            creator: msg.sender,
            createdAt: _now(),
            sourceCount: 0,
            active: true,
            exists: true,
            schemaId: schemaId,
            policyId: policyId,
            metadataHash: metadataHash
        });
        emit SubjectCreated(subjectId, msg.sender, policyId, schemaId, salt, metadataHash);
    }

    function setSubjectActive(bytes32 subjectId, bool active) external {
        Subject storage subject = _creatorSubject(subjectId);
        subject.active = active;
        emit SubjectActiveSet(subjectId, active);
    }

    /// @notice Moves a subject to a newer version of its current policy family.
    /// @dev Pending proposals created under the previous policy can no longer finalize: the state
    ///      engine treats a policy mismatch as superseded. Downgrades and cross-family moves are
    ///      rejected; a rollback is published as a new version.
    function migrateSubjectPolicy(bytes32 subjectId, bytes32 newPolicyId) external {
        Subject storage subject = _creatorSubject(subjectId);
        bytes32 fromPolicyId = subject.policyId;
        Policy storage current = _policies[fromPolicyId];
        Policy storage next = _policies[newPolicyId];
        if (!next.exists) revert PolicyNotFound(newPolicyId);
        if (next.familyId != current.familyId || next.version <= current.version) {
            revert InvalidMigration(fromPolicyId, newPolicyId);
        }
        subject.policyId = newPolicyId;
        emit SubjectPolicyMigrated(subjectId, fromPolicyId, newPolicyId);
    }

    // ---------------------------------------------------------------- sources

    /// @notice Adds, rotates, deactivates or reactivates a source of a subject.
    /// @dev Every call resets `activeSince` to now, so evidence observed under a previous
    ///      configuration (old signer, or before a deactivation) is never counted again.
    ///      A signer can back at most one active source per subject.
    ///      A `sourceId` names a slot, not an operator: slots are never released (the cap counts
    ///      every id ever configured), so a retired id may later carry an unrelated signer. An
    ///      operator epoch is identified by `(sourceId, signer, activeSince)`.
    function configureSource(bytes32 subjectId, bytes32 sourceId, address signer, bool active) external {
        Subject storage subject = _creatorSubject(subjectId);
        if (sourceId == bytes32(0)) revert InvalidSource();
        if (signer == address(0)) revert ZeroAddress();

        Source storage source = _sources[subjectId][sourceId];
        address previousSigner = source.signer;
        if (!source.exists) {
            if (subject.sourceCount >= MAX_SOURCES_PER_SUBJECT) revert TooManySources(MAX_SOURCES_PER_SUBJECT);
            subject.sourceCount += 1;
            _sourceIds[subjectId].push(sourceId);
            source.exists = true;
        } else if (source.active) {
            delete _signerSource[subjectId][previousSigner];
        }

        if (active) {
            bytes32 bound = _signerSource[subjectId][signer];
            if (bound != bytes32(0)) revert SignerAlreadyBound(signer, bound);
            _signerSource[subjectId][signer] = sourceId;
        }

        uint64 nowTs = _now();
        source.signer = signer;
        source.active = active;
        source.activeSince = nowTs;
        emit SourceConfigured(subjectId, sourceId, signer, previousSigner, active, nowTs);
    }

    // ------------------------------------------------------------------ views

    function computeSubjectId(address creator, bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), creator, salt));
    }

    function getSchema(bytes32 schemaId) external view returns (Schema memory) {
        return _schemas[schemaId];
    }

    function getSchemaStates(bytes32 schemaId) external view returns (bytes32[] memory) {
        return _schemaStates[schemaId];
    }

    function isValidState(bytes32 schemaId, bytes32 stateId) external view returns (bool) {
        return _allowedStates[schemaId][stateId];
    }

    function initialState(bytes32 schemaId) external view returns (bytes32) {
        Schema storage schema = _schemas[schemaId];
        if (!schema.exists) revert SchemaNotFound(schemaId);
        return schema.initialState;
    }

    function getPolicy(bytes32 policyId) external view returns (Policy memory) {
        return _policies[policyId];
    }

    function policySuccessor(bytes32 policyId) external view returns (bytes32) {
        return _successors[policyId];
    }

    function getSubject(bytes32 subjectId) external view returns (Subject memory) {
        return _subjects[subjectId];
    }

    function getSource(bytes32 subjectId, bytes32 sourceId) external view returns (Source memory) {
        return _sources[subjectId][sourceId];
    }

    /// @notice All sources ever configured for a subject (active and inactive), in registration
    ///         order. Length is bounded by `MAX_SOURCES_PER_SUBJECT`.
    function getSubjectSources(bytes32 subjectId) external view returns (SourceInfo[] memory infos) {
        bytes32[] storage ids = _sourceIds[subjectId];
        uint256 count = ids.length;
        infos = new SourceInfo[](count);
        for (uint256 i; i < count; ++i) {
            Source storage source = _sources[subjectId][ids[i]];
            infos[i] = SourceInfo({
                sourceId: ids[i], signer: source.signer, activeSince: source.activeSince, active: source.active
            });
        }
    }

    function sourceOfSigner(bytes32 subjectId, address signer) external view returns (bytes32) {
        return _signerSource[subjectId][signer];
    }

    function isAuthorizedSource(bytes32 subjectId, bytes32 sourceId, address signer) external view returns (bool) {
        Source storage source = _sources[subjectId][sourceId];
        return source.active && source.signer == signer;
    }

    // --------------------------------------------------------------- internal

    function _now() private view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(block.timestamp); // timestamps fit in uint64 for ~5.8e11 years
    }

    function _creatorSubject(bytes32 subjectId) private view returns (Subject storage subject) {
        subject = _subjects[subjectId];
        if (!subject.exists) revert SubjectNotFound(subjectId);
        if (msg.sender != subject.creator) revert Unauthorized(msg.sender);
    }
}
