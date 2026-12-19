// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";

/// @notice Stores on-chain evidence commitments and verifies EIP-712 source signatures.
contract ArkEvidence is IArkEvidence {
    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant EVIDENCE_TYPEHASH =
        keccak256("Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)");

    IArkRegistry public immutable registry;
    mapping(address => uint256) public nonces;
    mapping(bytes32 => EvidenceRecord) private evidenceRecords;
    mapping(bytes32 => bool) public digestUsed;

    event EvidenceSubmitted(
        bytes32 indexed evidenceId,
        bytes32 indexed subjectId,
        bytes32 indexed sourceId,
        bytes32 outcome,
        address signer,
        bytes32 evidenceHash
    );

    error InvalidEvidence();
    error InvalidSignature();
    error Replay();
    error UnauthorizedSource();

    constructor(address registry_) {
        if (registry_ == address(0)) revert InvalidEvidence();
        registry = IArkRegistry(registry_);
    }

    function domainSeparator() public view returns (bytes32) {
        return keccak256(abi.encode(
            EIP712_DOMAIN_TYPEHASH,
            keccak256("ARK Protocol"),
            keccak256("1"),
            block.chainid,
            address(this)
        ));
    }

    function evidenceDigest(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            EVIDENCE_TYPEHASH,
            subjectId,
            sourceId,
            evidenceHash,
            outcome,
            observedAt,
            validUntil,
            nonce
        ));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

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
        if (!subject.exists || !subject.active || evidenceHash == bytes32(0) || outcome == bytes32(0)) {
            revert InvalidEvidence();
        }
        IArkRegistry.Policy memory policy = registry.getPolicy(subject.policyId);
        if (!policy.exists || observedAt > block.timestamp || validUntil < block.timestamp) revert InvalidEvidence();
        if (validUntil < observedAt || uint256(validUntil) - uint256(observedAt) > policy.evidenceTTL) {
            revert InvalidEvidence();
        }

        bytes32 digest = evidenceDigest(
            subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce
        );
        if (digestUsed[digest]) revert Replay();

        address signer = _recover(digest, signature);
        if (nonce != nonces[signer]) revert Replay();
        if (!registry.isAuthorizedSource(subjectId, sourceId, signer)) revert UnauthorizedSource();

        nonces[signer] = nonce + 1;
        digestUsed[digest] = true;
        evidenceId = keccak256(abi.encode(digest, signer));

        evidenceRecords[evidenceId] = EvidenceRecord({
            subjectId: subjectId,
            sourceId: sourceId,
            evidenceHash: evidenceHash,
            outcome: outcome,
            observedAt: observedAt,
            validUntil: validUntil,
            signer: signer,
            exists: true
        });

        emit EvidenceSubmitted(evidenceId, subjectId, sourceId, outcome, signer, evidenceHash);
    }

    function getEvidence(bytes32 evidenceId) external view returns (EvidenceRecord memory) {
        return evidenceRecords[evidenceId];
    }

    function _recover(bytes32 digest, bytes calldata signature) private pure returns (address signer) {
        if (signature.length != 65) revert InvalidSignature();
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (uint256(s) > 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0) {
            revert InvalidSignature();
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) revert InvalidSignature();
        signer = ecrecover(digest, v, r, s);
        if (signer == address(0)) revert InvalidSignature();
    }
}
