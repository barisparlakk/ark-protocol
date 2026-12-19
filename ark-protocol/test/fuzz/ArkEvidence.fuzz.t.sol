// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "../core/ArkTestBase.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";

/// @notice Stateless fuzz tests for ArkEvidence: EIP-712 round trip, single-field mutation
///         rejection, malformed signatures, replay idempotence, strictly increasing observedAt,
///         and uint64 nonce bounds.
contract ArkEvidenceFuzzTest is ArkTestBase {
    uint256 private constant _SECP256K1_N =
        0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141;
    uint256 private constant _SECP256K1_HALF_N =
        0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    bytes32 private constant _DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant _EVIDENCE_TYPEHASH = keccak256(
        "Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)"
    );

    bytes32 internal secondSubject;

    function setUp() public override {
        super.setUp();
        vm.startPrank(creator);
        secondSubject = registry.createSubject(keccak256("second-subject"), POLICY, keccak256("metadata-2"));
        registry.configureSource(secondSubject, SOURCE_A, signerA, true);
        vm.stopPrank();
        _skip(1);
    }

    // ------------------------------------------------------------- helpers

    function _independentDigest(
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) private view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(_DOMAIN_TYPEHASH, keccak256("ARK Protocol"), keccak256("1"), block.chainid, address(evidence))
        );
        bytes32 structHash = keccak256(
            abi.encode(_EVIDENCE_TYPEHASH, subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce)
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _outcomeFromIndex(uint8 idx) private pure returns (bytes32) {
        uint256 r = idx % 3;
        if (r == 0) return UNKNOWN;
        if (r == 1) return HEALTHY;
        return OFFLINE;
    }

    function _differentOutcome(bytes32 current) private pure returns (bytes32) {
        if (current == OFFLINE) return HEALTHY;
        return OFFLINE;
    }

    // --------------------------------------------------------- EIP-712 round trip

    /// @notice Fuzz all signed EIP-712 fields and verify independent digest calculation,
    ///         submission acceptance, stored record integrity, and latestEvidenceId update.
    function testFuzz_eip712_roundTripValidSignerAccepted(
        uint256 signerKeySeed,
        bytes32 evidenceHash,
        uint8 outcomeIdx,
        uint64 observedOffset,
        uint64 validSpan,
        uint64 nonce
    ) public {
        vm.assume(evidenceHash != bytes32(0));
        uint256 signerKey = bound(signerKeySeed, 1, _SECP256K1_N - 1);
        address customSigner = vm.addr(signerKey);
        vm.assume(customSigner != signerA && customSigner != signerB && customSigner != signerC);

        bytes32 customSource = keccak256("fuzz-source");
        vm.prank(creator);
        registry.configureSource(subject, customSource, customSigner, true);

        // Advance past createdAt / activeSince so a full window of observedAt values exists.
        uint64 createdAt = registry.getSubject(subject).createdAt;
        _skip(100);
        uint64 nowTs = _now();

        uint64 observedAt = uint64(bound(uint256(observedOffset), uint256(createdAt), uint256(nowTs)));
        uint64 minSpan = nowTs - observedAt;
        if (minSpan > TTL) {
            observedAt = nowTs - uint64(TTL);
            minSpan = uint64(TTL);
        }
        uint64 span = uint64(bound(uint256(validSpan), uint256(minSpan), uint256(TTL)));
        uint64 validUntil = observedAt + span;
        bytes32 outcome = _outcomeFromIndex(outcomeIdx);

        bytes32 expectedDigest =
            _independentDigest(subject, customSource, evidenceHash, outcome, observedAt, validUntil, uint256(nonce));
        assertEq(
            evidence.hashEvidence(subject, customSource, evidenceHash, outcome, observedAt, validUntil, uint256(nonce)),
            expectedDigest
        );

        bytes memory sig = _sign(signerKey, expectedDigest);
        bytes32 expectedId = keccak256(abi.encode(expectedDigest, customSigner));

        vm.prank(stranger);
        bytes32 id = evidence.submitEvidence(
            subject, customSource, evidenceHash, outcome, observedAt, validUntil, uint256(nonce), sig
        );

        assertEq(id, expectedId);
        assertEq(evidence.latestEvidenceId(subject, customSource), id);

        IArkEvidence.EvidenceRecord memory rec = evidence.getEvidence(id);
        assertTrue(rec.exists);
        assertEq(rec.subjectId, subject);
        assertEq(rec.sourceId, customSource);
        assertEq(rec.evidenceHash, evidenceHash);
        assertEq(rec.outcome, outcome);
        assertEq(rec.signer, customSigner);
        assertEq(rec.observedAt, observedAt);
        assertEq(rec.validUntil, validUntil);
        assertEq(rec.nonce, nonce);
    }

    /// @notice Mutating any single signed field while keeping the original signature must be
    ///         rejected, even when the mutated field is individually valid on its own.
    function testFuzz_eip712_singleFieldMutationRejected(
        bytes32 evidenceHash,
        uint8 outcomeIdx,
        uint64 validSpan,
        uint64 nonce,
        uint8 fieldToMutate
    ) public {
        vm.assume(evidenceHash != bytes32(0));
        _skip(10);
        uint64 nowTs = _now();
        uint64 observedAt = nowTs - 1;
        uint64 span = uint64(bound(uint256(validSpan), 2, uint256(TTL) - 1));
        uint64 validUntil = observedAt + span;
        bytes32 outcome = _outcomeFromIndex(outcomeIdx);

        bytes memory sig =
            _signEvidence(keyA, subject, SOURCE_A, evidenceHash, outcome, observedAt, validUntil, uint256(nonce));

        bytes32 mSubject = subject;
        bytes32 mSource = SOURCE_A;
        bytes32 mHash = evidenceHash;
        bytes32 mOutcome = outcome;
        uint64 mObserved = observedAt;
        uint64 mValidUntil = validUntil;
        uint256 mNonce = uint256(nonce);

        uint256 which = fieldToMutate % 7;
        if (which == 0) {
            mSubject = secondSubject;
        } else if (which == 1) {
            mSource = SOURCE_B;
        } else if (which == 2) {
            mHash = bytes32(uint256(evidenceHash) ^ 1);
            if (mHash == bytes32(0)) mHash = bytes32(uint256(2));
        } else if (which == 3) {
            mOutcome = _differentOutcome(outcome);
        } else if (which == 4) {
            // Keep observedAt within [createdAt, nowTs] and validUntil - observedAt <= TTL.
            mObserved = observedAt + 1;
        } else if (which == 5) {
            mValidUntil = validUntil + 1;
        } else {
            mNonce = nonce == type(uint64).max ? 0 : uint256(nonce) + 1;
        }

        // The recovered signer on a mutated digest is an unrelated address (or zero), so
        // submitEvidence must revert (UnauthorizedSource or InvalidSigner).
        vm.expectRevert();
        evidence.submitEvidence(mSubject, mSource, mHash, mOutcome, mObserved, mValidUntil, mNonce, sig);
        assertEq(evidence.latestEvidenceId(mSubject, mSource), bytes32(0));
    }

    /// @notice Malformed signatures (non-65 length, high-s malleability, invalid v) must revert.
    function testFuzz_signature_malformedRejected(uint8 badV, uint256 highSSeed, uint8 badLenSeed) public {
        uint64 nowTs = _now();
        bytes32 h = keccak256("payload");
        bytes32 digest = evidence.hashEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, 1);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(keyA, digest);

        // 1. High-s malleable signature.
        uint256 highS = bound(highSSeed, _SECP256K1_HALF_N + 1, type(uint256).max);
        bytes memory highSSig = abi.encodePacked(r, bytes32(highS), v);
        vm.expectRevert(IArkEvidence.InvalidSignatureS.selector);
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, 1, highSSig);

        // 2. Invalid v (anything outside {27, 28}).
        vm.assume(badV != 27 && badV != 28);
        bytes memory badVSig = abi.encodePacked(r, s, badV);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureV.selector, badV));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, 1, badVSig);

        // 3. Invalid length (anything other than 65).
        uint256 badLen = bound(uint256(badLenSeed), 0, 128);
        if (badLen == 65) badLen = 64;
        bytes memory badLenSig = new bytes(badLen);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, badLen));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, 1, badLenSig);
    }

    // -------------------------------------------------------- replay / idempotence

    /// @notice Submitting the exact same signed evidence twice returns the same id, emits no
    ///         second event, and leaves latestEvidenceId unchanged (even after a newer item lands).
    function testFuzz_submitEvidence_replayIdempotent(
        bytes32 evidenceHash,
        uint8 outcomeIdx,
        uint64 spanSeed,
        uint64 nonce,
        uint64 replayDelaySeed,
        bool landNewerFirst
    ) public {
        vm.assume(evidenceHash != bytes32(0));
        uint64 t1 = _now();
        uint64 span = uint64(bound(uint256(spanSeed), 2, uint256(TTL)));
        uint64 validUntil = t1 + span;
        bytes32 outcome = _outcomeFromIndex(outcomeIdx);

        bytes memory sig =
            _signEvidence(keyA, subject, SOURCE_A, evidenceHash, outcome, t1, validUntil, uint256(nonce));
        bytes32 id1 = evidence.submitEvidence(subject, SOURCE_A, evidenceHash, outcome, t1, validUntil, uint256(nonce), sig);

        bytes32 expectedLatest = id1;
        uint64 maxDelay = span;

        if (landNewerFirst) {
            _skip(1);
            uint64 t2 = _now();
            bytes32 h2 = keccak256(abi.encode("newer", evidenceHash));
            uint64 nonce2 = nonce == type(uint64).max ? 0 : nonce + 1;
            bytes memory sig2 =
                _signEvidence(keyA, subject, SOURCE_A, h2, _differentOutcome(outcome), t2, t2 + 60, uint256(nonce2));
            expectedLatest = evidence.submitEvidence(
                subject, SOURCE_A, h2, _differentOutcome(outcome), t2, t2 + 60, uint256(nonce2), sig2
            );
            maxDelay = validUntil - t2;
        }

        uint64 delay = uint64(bound(uint256(replayDelaySeed), 0, uint256(maxDelay)));
        _skip(delay);

        vm.recordLogs();
        vm.prank(stranger);
        bytes32 replayId =
            evidence.submitEvidence(subject, SOURCE_A, evidenceHash, outcome, t1, validUntil, uint256(nonce), sig);

        assertEq(replayId, id1);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), expectedLatest);
    }

    // --------------------------------------------------- strictly increasing observedAt

    /// @notice Per (subject, source), observedAt must strictly increase for distinct items,
    ///         regardless of whether the signer's unordered uint64 nonce goes up, down, or repeats.
    function testFuzz_submitEvidence_observedAtStrictlyIncreasing(
        uint64 firstOffset,
        uint64 secondOffset,
        uint64 nonce1,
        uint64 nonce2
    ) public {
        uint64 createdAt = registry.getSubject(subject).createdAt;
        _skip(80);
        uint64 nowTs = _now();

        uint64 obs1 = uint64(bound(uint256(firstOffset), uint256(createdAt), uint256(nowTs)));
        uint64 obs2 = uint64(bound(uint256(secondOffset), uint256(createdAt), uint256(nowTs)));

        uint64 valid1 = nowTs + 20;
        uint64 valid2 = nowTs + 20;
        bytes32 h1 = keccak256("obs-1");
        bytes32 h2 = keccak256("obs-2");

        bytes memory sig1 = _signEvidence(keyA, subject, SOURCE_A, h1, OFFLINE, obs1, valid1, uint256(nonce1));
        bytes32 id1 = evidence.submitEvidence(subject, SOURCE_A, h1, OFFLINE, obs1, valid1, uint256(nonce1), sig1);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id1);

        bytes memory sig2 = _signEvidence(keyA, subject, SOURCE_A, h2, HEALTHY, obs2, valid2, uint256(nonce2));

        if (obs2 <= obs1) {
            vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, obs2, obs1));
            evidence.submitEvidence(subject, SOURCE_A, h2, HEALTHY, obs2, valid2, uint256(nonce2), sig2);
            assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id1);
        } else {
            bytes32 id2 = evidence.submitEvidence(subject, SOURCE_A, h2, HEALTHY, obs2, valid2, uint256(nonce2), sig2);
            assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id2);
            assertEq(evidence.getEvidence(id2).observedAt, obs2);
            assertEq(evidence.getEvidence(id2).nonce, nonce2);
        }
    }

    // -------------------------------------------------------- NonceOutOfRange

    /// @notice Any nonce strictly above type(uint64).max must revert with NonceOutOfRange; any
    ///         nonce within uint64 must be accepted and stored losslessly.
    function testFuzz_submitEvidence_nonceBounds(uint256 outOfRangeNonce, uint64 validNonce) public {
        uint256 badNonce = bound(outOfRangeNonce, uint256(type(uint64).max) + 1, type(uint256).max);
        uint64 nowTs = _now();
        bytes32 h = keccak256("nonce-check");

        bytes memory badSig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, badNonce);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.NonceOutOfRange.selector, badNonce));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, badNonce, badSig);

        bytes memory goodSig =
            _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, uint256(validNonce));
        bytes32 id =
            evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, nowTs, nowTs + 60, uint256(validNonce), goodSig);
        assertEq(evidence.getEvidence(id).nonce, validNonce);
    }
}
