// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";

contract ArkEvidenceTest is ArkTestBase {
    uint256 private constant N = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141;

    // ------------------------------------------------------------ EIP-712

    function _manualDomain(uint256 chainId, address verifying) private pure returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("ARK Protocol")),
                keccak256(bytes("1")),
                chainId,
                verifying
            )
        );
    }

    function _manualDigest(
        uint256 chainId,
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) private view returns (bytes32) {
        bytes32 typeHash = keccak256(
            "Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)"
        );
        bytes32 structHash =
            keccak256(abi.encode(typeHash, subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce));
        return keccak256(abi.encodePacked(hex"1901", _manualDomain(chainId, address(evidence)), structHash));
    }

    function test_eip712_domainMatchesSpec() public view {
        assertEq(evidence.domainSeparator(), _manualDomain(block.chainid, address(evidence)));
        (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifying,
            bytes32 salt,
            uint256[] memory ext
        ) = evidence.eip712Domain();
        assertEq(fields, hex"0f");
        assertEq(name, "ARK Protocol");
        assertEq(version, "1");
        assertEq(chainId, block.chainid);
        assertEq(verifying, address(evidence));
        assertEq(salt, bytes32(0));
        assertEq(ext.length, 0);
    }

    /// The digest is computed independently of the contract and a signature over it is accepted.
    function test_eip712_independentDigestAccepted() public {
        uint64 observedAt = _now();
        uint64 validUntil = observedAt + 60;
        bytes32 h = keccak256("payload");
        bytes32 digest = _manualDigest(block.chainid, subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0);
        assertEq(evidence.hashEvidence(subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0), digest);

        bytes32 id =
            evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0, _sign(keyA, digest));
        assertEq(id, keccak256(abi.encode(digest, signerA)));
    }

    function test_eip712_chainForkRecomputesSeparator() public {
        bytes32 before = evidence.domainSeparator();
        vm.chainId(10_143);
        assertTrue(evidence.domainSeparator() != before);
        assertEq(evidence.domainSeparator(), _manualDomain(10_143, address(evidence)));
    }

    // ------------------------------------------------------------- recording

    function test_submit_storesRecordAndEmits() public {
        uint64 observedAt = _now() - 5;
        uint64 validUntil = observedAt + 100;
        bytes32 h = keccak256("payload");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0);
        bytes32 expectedId = keccak256(
            abi.encode(evidence.hashEvidence(subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0), signerA)
        );

        vm.expectEmit(address(evidence));
        emit IArkEvidence.EvidenceSubmitted(
            expectedId, subject, SOURCE_A, signerA, OFFLINE, h, observedAt, validUntil, 0
        );
        vm.prank(stranger); // anyone can relay
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0, sig);
        assertEq(id, expectedId);

        IArkEvidence.EvidenceRecord memory r = evidence.getEvidence(id);
        assertEq(r.subjectId, subject);
        assertEq(r.sourceId, SOURCE_A);
        assertEq(r.evidenceHash, h);
        assertEq(r.outcome, OFFLINE);
        assertEq(r.signer, signerA);
        assertEq(r.observedAt, observedAt);
        assertEq(r.validUntil, validUntil);
        assertEq(r.nonce, 0);
        assertTrue(r.exists);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id);
        (bytes32 latestId, IArkEvidence.EvidenceRecord memory latest) = evidence.getLatestEvidence(subject, SOURCE_A);
        assertEq(latestId, id);
        assertEq(latest.outcome, OFFLINE);
    }

    function test_constructor_rejectsZeroRegistry() public {
        vm.expectRevert(IArkEvidence.InvalidRegistry.selector);
        new ArkEvidence(address(0));
    }

    // ----------------------------------------------------------------- replay

    /// Replaying the latest landed item is a no-op: same id back, no new record, no event.
    function test_replay_landedSignatureIsNoOp() public {
        uint64 t = _now();
        bytes32 h = keccak256("p");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, t, t + 60, 0);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 0, sig);

        _skip(1);
        vm.recordLogs();
        vm.prank(stranger);
        assertEq(evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 0, sig), id);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id);
    }

    /// Replaying an already-recorded item stays idempotent after `validUntil` passes and after a
    /// policy migration that shortens `evidenceTTL`.
    function test_replay_idempotentPastValidUntilAndShorteningMigration() public {
        uint64 t = _now();
        bytes32 h = keccak256("p-idemp");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, t, t + 90, 42);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 90, 42, sig);

        // Case 1: policy migrates to shorter TTL (60s < span 90s).
        uint256 snap = vm.snapshotState();
        IArkRegistry.PolicyConfig memory v2 = _config(2, 2, 6_000);
        v2.previousPolicyId = POLICY;
        v2.evidenceTTL = 60;
        bytes32 v2Id = keccak256("EVID-SHORT-TTL");
        registry.registerPolicy(v2Id, v2);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2Id);
        vm.recordLogs();
        assertEq(evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 90, 42, sig), id);
        assertEq(vm.getRecordedLogs().length, 0);
        vm.revertToState(snap);

        // Case 2: past `validUntil`.
        _warp(t + 91);
        vm.recordLogs();
        assertEq(evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 90, 42, sig), id);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    /// Idempotent short-circuit still requires an active subject, a valid signature, and a
    /// currently authorized signer: unsigned, unauthorized, or revoked callers cannot short-circuit.
    function test_replay_requiresAuthorizedValidSignature() public {
        uint64 t = _now();
        bytes32 h = keccak256("p-auth");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, t, t + 60, 1);
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 1, sig);

        // Unsigned / wrong-length call cannot probe or short-circuit.
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, 0));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 1, "");

        // Signature from an unauthorized key reverts UnauthorizedSource.
        bytes memory badSig = _signEvidence(keyD, subject, SOURCE_A, h, OFFLINE, t, t + 60, 1);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerD));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 1, badSig);

        // Deactivating the source revokes the short-circuit for that signer.
        uint256 snap = vm.snapshotState();
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerA));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 1, sig);
        vm.revertToState(snap);

        // Deactivating the subject reverts SubjectNotActive.
        vm.prank(creator);
        registry.setSubjectActive(subject, false);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.SubjectNotActive.selector, subject));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 1, sig);
    }

    /// Replaying a superseded item cannot roll the source back: the latest pointer stays on the
    /// newer observation.
    function test_replay_supersededSignatureCannotRollBack() public {
        uint64 t1 = _now();
        bytes memory sig1 = _signEvidence(keyA, subject, SOURCE_A, keccak256("p1"), OFFLINE, t1, t1 + 60, 0);
        bytes32 id1 = evidence.submitEvidence(subject, SOURCE_A, keccak256("p1"), OFFLINE, t1, t1 + 60, 0, sig1);
        _skip(1);
        bytes32 id2 = _submit(keyA, SOURCE_A, HEALTHY);

        vm.recordLogs();
        assertEq(evidence.submitEvidence(subject, SOURCE_A, keccak256("p1"), OFFLINE, t1, t1 + 60, 0, sig1), id1);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id2);
        assertEq(evidence.getEvidence(id2).outcome, HEALTHY);
    }

    /// An older signature that never landed cannot land after a newer observation: the signed
    /// item is new, but it is not newer than the source's latest.
    function test_replay_olderUnlandedSignatureRejected() public {
        uint64 t1 = _now();
        bytes memory old = _signEvidence(keyA, subject, SOURCE_A, keccak256("old"), OFFLINE, t1, t1 + 60, 7);
        _skip(1);
        bytes32 latest = _submit(keyA, SOURCE_A, HEALTHY);
        uint64 latestAt = evidence.getEvidence(latest).observedAt;

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, t1, latestAt));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("old"), OFFLINE, t1, t1 + 60, 7, old);

        // Re-signing the same observation time with another nonce does not get around it either.
        bytes memory same =
            _signEvidence(keyA, subject, SOURCE_A, keccak256("same"), OFFLINE, latestAt, latestAt + 60, 8);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, latestAt, latestAt));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("same"), OFFLINE, latestAt, latestAt + 60, 8, same);
    }

    /// The nonce is signer-chosen and unordered: values may repeat or go backwards across
    /// observations. It must fit in the stored uint64.
    function test_nonce_unorderedAndBounded() public {
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p1"), OFFLINE, t, t + 60, 5);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p1"), OFFLINE, t, t + 60, 5, sig);

        _skip(1);
        t = _now();
        sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p2"), OFFLINE, t, t + 60, 5); // repeated
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p2"), OFFLINE, t, t + 60, 5, sig);

        _skip(1);
        t = _now();
        uint256 maxNonce = type(uint64).max;
        sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p3"), OFFLINE, t, t + 60, maxNonce);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, keccak256("p3"), OFFLINE, t, t + 60, maxNonce, sig);
        assertEq(evidence.getEvidence(id).nonce, type(uint64).max);

        _skip(1);
        t = _now();
        uint256 tooBig = maxNonce + 1;
        sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p4"), OFFLINE, t, t + 60, tooBig);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.NonceOutOfRange.selector, tooBig));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p4"), OFFLINE, t, t + 60, tooBig, sig);
    }

    /// An item that can never land (here: it expired before anyone relayed it) does not block the
    /// signer's later items, on this subject or any other.
    function test_unlandableItemDoesNotStallLaterItems() public {
        uint64 t1 = _now();
        bytes memory stuck = _signEvidence(keyA, subject, SOURCE_A, keccak256("stuck"), OFFLINE, t1, t1 + 5, 0);
        _skip(1);
        uint64 t2 = _now();
        bytes memory later = _signEvidence(keyA, subject, SOURCE_A, keccak256("later"), OFFLINE, t2, t2 + 60, 1);

        _skip(10);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, t1, t1 + 5));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("stuck"), OFFLINE, t1, t1 + 5, 0, stuck);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, keccak256("later"), OFFLINE, t2, t2 + 60, 1, later);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id);
    }

    /// A signature for subject 1 cannot be replayed against subject 2, even when the same signer
    /// is authorized for the same sourceId on both.
    function test_replay_crossSubjectRejected() public {
        vm.prank(creator);
        bytes32 subject2 = registry.createSubject(keccak256("second"), POLICY, bytes32(0));
        vm.prank(creator);
        registry.configureSource(subject2, SOURCE_A, signerA, true);
        _skip(1);

        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectPartialRevert(IArkEvidence.UnauthorizedSource.selector);
        evidence.submitEvidence(subject2, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    function test_replay_crossChainRejected() public {
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.chainId(10_143);
        vm.expectPartialRevert(IArkEvidence.UnauthorizedSource.selector);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    function test_replay_crossSourceRejected() public {
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectPartialRevert(IArkEvidence.UnauthorizedSource.selector);
        evidence.submitEvidence(subject, SOURCE_B, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    // ---------------------------------------------------------- authorization

    function test_unauthorizedSigner() public {
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyD, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerD));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    function test_deactivatedSourceCannotSubmit() public {
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false);
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerA));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    function test_rotatedSignerCannotSubmit() public {
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_A, signerD, true);
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerA));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
        // The new key works.
        _submit(keyD, SOURCE_A, OFFLINE);
    }

    function test_inactiveOrUnknownSubject() public {
        uint64 t = _now();
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.SubjectNotActive.selector, bytes32(0)));
        evidence.submitEvidence(bytes32(0), SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, new bytes(65));

        vm.prank(creator);
        registry.setSubjectActive(subject, false);
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.SubjectNotActive.selector, subject));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }

    // ------------------------------------------------------------- validation

    function test_outcomeMustBeSchemaState() public {
        uint64 t = _now();
        bytes32 bogus = keccak256("DEGRADED");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), bogus, t, t + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidOutcome.selector, bogus));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), bogus, t, t + 60, 0, sig);

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidOutcome.selector, bytes32(0)));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), bytes32(0), t, t + 60, 0, sig);
    }

    function test_zeroEvidenceHashRejected() public {
        uint64 t = _now();
        vm.expectRevert(IArkEvidence.InvalidEvidenceHash.selector);
        evidence.submitEvidence(subject, SOURCE_A, bytes32(0), OFFLINE, t, t + 60, 0, new bytes(65));
    }

    function test_expiredEvidenceRejected() public {
        uint64 observedAt = _now() - 100;
        uint64 validUntil = _now() - 1;
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, observedAt, validUntil));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);
    }

    function test_validUntilNowAccepted() public {
        uint64 observedAt = _now() - 5;
        uint64 validUntil = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);
    }

    function test_futureObservedAtRejected() public {
        uint64 observedAt = _now() + 1;
        uint64 validUntil = observedAt + 60;
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, observedAt, validUntil));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);
    }

    function test_observedBeforeSubjectCreationRejected() public {
        uint64 observedAt = uint64(T0 - 1);
        uint64 validUntil = observedAt + 60;
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, observedAt, validUntil));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);
    }

    function test_ttlAbovePolicyRejected() public {
        uint64 observedAt = _now();
        uint64 validUntil = observedAt + TTL + 1;
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.EvidenceTTLExceeded.selector, TTL + 1, TTL));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);

        // Exactly TTL is fine.
        validUntil = observedAt + TTL;
        sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, observedAt, validUntil, 0, sig);
    }

    function test_olderObservationThanLatestRejected() public {
        bytes32 firstId = _submit(keyA, SOURCE_A, OFFLINE);
        uint64 latest = evidence.getEvidence(firstId).observedAt;
        vm.warp(vm.getBlockTimestamp() + 10);
        uint64 older = latest - 1;
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), HEALTHY, older, older + 60, 1);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, older, latest));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), HEALTHY, older, older + 60, 1, sig);
    }

    // ------------------------------------------------------------- signatures

    function _parts(bytes32 digest) private pure returns (uint8 v, bytes32 r, bytes32 s) {
        (v, r, s) = vm.sign(0xA11CE, digest);
    }

    function test_signature_highSRejected() public {
        uint64 t = _now();
        bytes32 digest = evidence.hashEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        (uint8 v, bytes32 r, bytes32 s) = _parts(digest);
        // Malleated twin: (r, n - s, v ^ 1) recovers the same signer.
        bytes memory twin = abi.encodePacked(r, bytes32(N - uint256(s)), v == 27 ? uint8(28) : uint8(27));
        assertEq(ecrecover(digest, v == 27 ? 28 : 27, r, bytes32(N - uint256(s))), signerA);
        vm.expectRevert(IArkEvidence.InvalidSignatureS.selector);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, twin);
    }

    function test_signature_badVRejected() public {
        uint64 t = _now();
        bytes32 digest = evidence.hashEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        (uint8 v, bytes32 r, bytes32 s) = _parts(digest);
        uint8[3] memory bad = [uint8(v - 27), uint8(29), uint8(0xff)];
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureV.selector, bad[i]));
            evidence.submitEvidence(
                subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, abi.encodePacked(r, s, bad[i])
            );
        }
    }

    function test_signature_wrongLengthRejected() public {
        uint64 t = _now();
        bytes32 digest = evidence.hashEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0);
        (uint8 v, bytes32 r, bytes32 s) = _parts(digest);
        // EIP-2098 compact form (r, yParity|s) is rejected.
        bytes32 vs = bytes32(uint256(s) | (uint256(v - 27) << 255));
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, 64));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, abi.encodePacked(r, vs));

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, 66));
        evidence.submitEvidence(
            subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, abi.encodePacked(r, s, v, uint8(0))
        );
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, 0));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, "");
    }

    function test_signature_zeroRecoveryRejected() public {
        uint64 t = _now();
        bytes memory sig = abi.encodePacked(bytes32(0), bytes32(uint256(1)), uint8(27));
        vm.expectRevert(IArkEvidence.InvalidSigner.selector);
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 0, sig);
    }
}
