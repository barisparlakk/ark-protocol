// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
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
        assertEq(evidence.nonces(signerA), 1);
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

    function test_replay_sameSignatureRejected() public {
        uint64 t = _now();
        bytes32 h = keccak256("p");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, t, t + 60, 0);
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 0, sig);

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, t, t));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, t, t + 60, 0, sig);

        // The nonce was consumed as well.
        assertEq(evidence.nonces(signerA), 1);
    }

    function test_replay_sameNonceDifferentPayloadRejected() public {
        uint64 t = _now();
        evidence.submitEvidence(
            subject,
            SOURCE_A,
            keccak256("p1"),
            OFFLINE,
            t,
            t + 60,
            0,
            _signEvidence(keyA, subject, SOURCE_A, keccak256("p1"), OFFLINE, t, t + 60, 0)
        );
        _skip(1);
        uint64 t2 = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p2"), HEALTHY, t2, t2 + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidNonce.selector, signerA, 1, 0));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p2"), HEALTHY, t2, t2 + 60, 0, sig);
    }

    function test_replay_futureNonceRejected() public {
        uint64 t = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 5);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidNonce.selector, signerA, 0, 5));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), OFFLINE, t, t + 60, 5, sig);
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
