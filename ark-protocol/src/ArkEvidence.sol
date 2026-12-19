// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";

/// @title ArkEvidence
/// @notice Stores evidence commitments signed by authorized sources (EIP-712).
/// @dev Domain: name "ARK Protocol", version "1", chainId = block.chainid, verifyingContract =
///      this contract. Only 65-byte (r, s, v) signatures with v in {27, 28} and low-s are accepted;
///      EIP-2098 compact signatures are rejected. Replay protection is a strict per-signer
///      sequential nonce. Each (subject, source) keeps a pointer to its latest observation, which
///      the state engine reads; observations per (subject, source) must be strictly increasing in
///      `observedAt`.
contract ArkEvidence is IArkEvidence {
    bytes32 private constant _DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant _NAME_HASH = keccak256("ARK Protocol");
    bytes32 private constant _VERSION_HASH = keccak256("1");
    uint256 private constant _SECP256K1_HALF_N = 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    bytes32 public constant EVIDENCE_TYPEHASH = keccak256(
        "Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)"
    );

    IArkRegistry public immutable registry;

    uint256 private immutable _cachedChainId;
    bytes32 private immutable _cachedDomainSeparator;
    address private immutable _cachedThis;

    mapping(address signer => uint256) public nonces;
    mapping(bytes32 evidenceId => EvidenceRecord) private _records;
    mapping(bytes32 subjectId => mapping(bytes32 sourceId => bytes32 evidenceId)) public latestEvidenceId;

    constructor(address registry_) {
        if (registry_ == address(0)) revert InvalidRegistry();
        registry = IArkRegistry(registry_);
        _cachedChainId = block.chainid;
        _cachedThis = address(this);
        _cachedDomainSeparator = _buildDomainSeparator();
    }

    // ---------------------------------------------------------------- EIP-712

    /// @notice EIP-712 domain separator. Recomputed if the chain id changed since deployment.
    function domainSeparator() public view returns (bytes32) {
        if (block.chainid == _cachedChainId && address(this) == _cachedThis) return _cachedDomainSeparator;
        return _buildDomainSeparator();
    }

    /// @notice EIP-5267 domain description.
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
        )
    {
        return (hex"0f", "ARK Protocol", "1", block.chainid, address(this), bytes32(0), new uint256[](0));
    }

    /// @notice EIP-712 digest a source signs for one piece of evidence.
    function hashEvidence(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(EVIDENCE_TYPEHASH, subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce)
        );
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    // -------------------------------------------------------------- submission

    /// @notice Records evidence signed by an authorized source. Anyone may relay it.
    /// @dev Checks, in order: subject active, payload hash set, outcome is a schema state,
    ///      observation window valid and within the policy TTL, observation newer than the
    ///      source's latest, signature well-formed, signer authorized for `sourceId`, nonce.
    function submitEvidence(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce,
        bytes calldata signature
    ) external returns (bytes32 evidenceId) {
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.exists || !subject.active) revert SubjectNotActive(subjectId);
        if (evidenceHash == bytes32(0)) revert InvalidEvidenceHash();
        if (!registry.isValidState(subject.schemaId, outcome)) revert InvalidOutcome(outcome);
        _checkWindow(subject, observedAt, validUntil);

        bytes32 latestId = latestEvidenceId[subjectId][sourceId];
        if (latestId != bytes32(0)) {
            uint64 latestObservedAt = _records[latestId].observedAt;
            if (observedAt <= latestObservedAt) revert StaleObservation(observedAt, latestObservedAt);
        }

        bytes32 digest = hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce);
        address signer = _recover(digest, signature);
        if (!registry.isAuthorizedSource(subjectId, sourceId, signer)) revert UnauthorizedSource(sourceId, signer);
        uint256 expected = nonces[signer];
        if (nonce != expected) revert InvalidNonce(signer, expected, nonce);
        nonces[signer] = expected + 1;

        evidenceId = keccak256(abi.encode(digest, signer));
        // Unreachable while nonces are strictly sequential; kept as a cheap invariant guard.
        if (_records[evidenceId].exists) revert DuplicateEvidence(evidenceId);

        _records[evidenceId] = EvidenceRecord({
            subjectId: subjectId,
            sourceId: sourceId,
            evidenceHash: evidenceHash,
            outcome: outcome,
            signer: signer,
            observedAt: observedAt,
            exists: true,
            validUntil: validUntil,
            // forge-lint: disable-next-line(unsafe-typecast)
            nonce: uint64(nonce) // nonce == nonces[signer], which only grows by one per submission
        });
        latestEvidenceId[subjectId][sourceId] = evidenceId;

        emit EvidenceSubmitted(
            evidenceId, subjectId, sourceId, signer, outcome, evidenceHash, observedAt, validUntil, nonce
        );
    }

    // ------------------------------------------------------------------ views

    function getEvidence(bytes32 evidenceId) external view returns (EvidenceRecord memory) {
        return _records[evidenceId];
    }

    function getLatestEvidence(bytes32 subjectId, bytes32 sourceId)
        external
        view
        returns (bytes32 evidenceId, EvidenceRecord memory record)
    {
        evidenceId = latestEvidenceId[subjectId][sourceId];
        record = _records[evidenceId];
    }

    // --------------------------------------------------------------- internal

    function _checkWindow(IArkRegistry.Subject memory subject, uint64 observedAt, uint64 validUntil) private view {
        // forge-lint: disable-next-line(block-timestamp)
        if (observedAt < subject.createdAt || observedAt > block.timestamp || validUntil < block.timestamp) {
            revert InvalidObservationWindow(observedAt, validUntil);
        }
        uint256 ttl = registry.getPolicy(subject.policyId).evidenceTTL;
        uint256 span = uint256(validUntil) - uint256(observedAt);
        if (span > ttl) revert EvidenceTTLExceeded(span, ttl);
    }

    function _buildDomainSeparator() private view returns (bytes32) {
        return keccak256(abi.encode(_DOMAIN_TYPEHASH, _NAME_HASH, _VERSION_HASH, block.chainid, address(this)));
    }

    function _recover(bytes32 digest, bytes calldata signature) private pure returns (address signer) {
        if (signature.length != 65) revert InvalidSignatureLength(signature.length);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (uint256(s) > _SECP256K1_HALF_N) revert InvalidSignatureS();
        if (v != 27 && v != 28) revert InvalidSignatureV(v);
        signer = ecrecover(digest, v, r, s);
        if (signer == address(0)) revert InvalidSigner();
    }
}
