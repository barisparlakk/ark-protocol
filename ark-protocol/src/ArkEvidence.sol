// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";

/// @title ArkEvidence
/// @notice Stores evidence commitments signed by authorized sources (EIP-712).
/// @dev Domain: name "ARK Protocol", version "1", chainId = block.chainid, verifyingContract =
///      this contract. Only 65-byte (r, s, v) signatures with v in {27, 28} and low-s are accepted;
///      EIP-2098 compact signatures are rejected.
///      Replay protection: observations per (subject, source) must be strictly increasing in
///      `observedAt`, the recovered signer must be the source's current authorized signer, and an
///      `evidenceId` is recorded at most once. The signed `nonce` is a signer-chosen value with no
///      on-chain ordering (it only distinguishes otherwise identical payloads), so one item that
///      cannot land never blocks the signer's later items. Each (subject, source) keeps a pointer
///      to its latest observation, which the state engine reads.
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
    ///      nonce fits in uint64, signature well-formed, signer authorized for `sourceId`. If the
    ///      resulting `evidenceId` is already recorded, it is returned without any state change or
    ///      event (idempotent relay, even past `validUntil` or after a TTL-shortening migration).
    ///      Otherwise: observation window valid and within the policy TTL, and observation strictly
    ///      newer than the source's latest.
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
        if (nonce > type(uint64).max) revert NonceOutOfRange(nonce);

        bytes32 digest = hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce);
        address signer = _recover(digest, signature);
        if (!registry.isAuthorizedSource(subjectId, sourceId, signer)) revert UnauthorizedSource(sourceId, signer);

        evidenceId = keccak256(abi.encode(digest, signer));
        // A relay of an item that already landed (front-run copy, retried bundle) is a no-op,
        // even if `validUntil` has since passed or the subject migrated to a shorter TTL.
        if (_records[evidenceId].exists) return evidenceId;

        _checkWindow(subject, observedAt, validUntil);
        bytes32 latestId = latestEvidenceId[subjectId][sourceId];
        if (latestId != bytes32(0)) {
            uint64 latestObservedAt = _records[latestId].observedAt;
            if (observedAt <= latestObservedAt) revert StaleObservation(observedAt, latestObservedAt);
        }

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
            nonce: uint64(nonce) // checked against type(uint64).max above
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
