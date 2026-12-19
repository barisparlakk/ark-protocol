// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 2: regression tests for pass-1 findings that the ABI v1 candidate fixes.
// Each test replays the pass-1 attack against v1 and asserts that it now fails (revert or
// closed-out proposal). A failure here means a fix regressed.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {
    ArkPass2Base,
    CheapFailOpenVerifier,
    BigReturnBombVerifier,
    FalseVerifier,
    TargetVerifier
} from "./ArkPass2Base.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";
import {IArkVerifier} from "../../src/interfaces/IArkVerifier.sol";

/// @dev Foundry 1.10.1 cheatcode not declared in forge-std 1.9.7's Vm.sol.
interface IVmEip712 {
    function eip712HashTypedData(string calldata jsonData) external pure returns (bytes32 digest);
}

contract ArkPass2RegressionTest is ArkPass2Base {
    uint256 private nextSalt;

    function _freshSubject(IArkRegistry.PolicyConfig memory config) private returns (bytes32) {
        ++nextSalt;
        return _subjectWithPolicy(keccak256(abi.encode("R-POLICY", nextSalt)), config, keccak256(abi.encode(nextSalt)));
    }

    // ------------------------------------------------------------------ C-01

    /// C-01 (pass 1: free repeatable challenges, upheld restarts the window, no resolver deadline).
    /// v1: stakeholders only, one challenge per stakeholder and none after the original deadline,
    /// resolver timeout expires the proposal.
    function test_C01_challengeIsGatedSingleAndTimeBounded() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, stranger));
        engine.challenge(pid, REASON);

        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.prank(creator);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, pid, IArkStateEngine.ProposalStatus.Challenged
            )
        );
        engine.challenge(pid, REASON);

        // Silent resolver: the proposal no longer sticks forever (pass 1 warped 365 days).
        _warp(_proposal(pid).challengedAt + RESOLUTION + 1);
        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(pid, subject, IArkStateEngine.ExpiryReason.ResolverTimeout);
        engine.expireProposal(pid);

        // Dismissal no longer ends the dispute game early: the same stakeholder cannot challenge
        // twice, and finalize still waits for the original deadline.
        _skip(1);
        _submit(keyC, SOURCE_C, OFFLINE);
        bytes32 pid2 = engine.proposeTransition(subject, OFFLINE);
        vm.prank(signerC);
        engine.challenge(pid2, REASON);
        vm.prank(resolver);
        engine.dismissChallenge(pid2);
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid2));
        engine.challenge(pid2, REASON);
        uint64 deadline = _proposal(pid2).challengeDeadline;
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, deadline));
        engine.finalize(pid2);
        _warp(deadline);
        // Finalize re-checks the evidence; A and B's t=1010 reports have lapsed by now.
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        engine.finalize(pid2);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    // ------------------------------------------------------------------ H-01

    /// H-01 (pass 1: 5 sources, 2 OFFLINE + 3 HEALTHY, the 2-item minority set was accepted).
    /// v1: the proposer cannot choose the set; the dissent of every fresh source counts.
    function test_H01_minorityCannotOmitDissent() public {
        _addDE(subject);
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY);
        _submit(keyD, SOURCE_D, HEALTHY);
        _submit(keyE, SOURCE_E, HEALTHY);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 5, 6_000));
        engine.proposeTransition(subject, OFFLINE);

        bytes32 healthy = engine.proposeTransition(subject, HEALTHY);
        assertEq(_proposal(healthy).participants, 5);
        assertEq(_proposal(healthy).agreeing, 3);
    }

    // ------------------------------------------------------------------ H-02

    /// H-02 (pass 1: t=1000 OFFLINE evidence re-proposed after a HEALTHY transition rolled state back).
    /// v1: only each source's latest evidence counts, and only if observed after the last transition.
    function test_H02_staleEvidenceCannotRollBackState() public {
        bytes32 p1 = _proposeWithTwo(OFFLINE);
        _skip(CHALLENGE);
        engine.finalize(p1);

        _skip(1);
        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, HEALTHY);
        bytes32 p2 = engine.proposeTransition(subject, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p2);

        // The t=1010 OFFLINE evidence is no longer any source's latest, and the HEALTHY evidence
        // predates the v2 transition, so nothing can drive a proposal.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, OFFLINE);
        assertEq(engine.getState(subject).currentState, HEALTHY);
        assertEq(engine.getState(subject).version, 2);
    }

    /// H-02b (pass 1: finalize 30 days after evidence expiry). v1: an unchallenged proposal cannot
    /// finalize after `expiresAt = challengeDeadline + evidenceTTL`.
    function test_H02b_unchallengedFinalizeWindowIsBounded() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        uint64 expiresAt = _proposal(pid).expiresAt;
        assertEq(expiresAt, _proposal(pid).proposedAt + CHALLENGE + TTL);

        _warp(expiresAt + 1);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.FinalizationWindowElapsed.selector, expiresAt));
        engine.finalize(pid);
        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(pid, subject, IArkStateEngine.ExpiryReason.FinalizationWindowElapsed);
        engine.expireProposal(pid);
    }

    // ------------------------------------------------------------------ H-03

    /// H-03 (pass 1: revoked and rotated keys' evidence still formed a quorum).
    /// v1 propose-time: evidence must be signed by the source's current signer and observed after
    /// its `activeSince`. (Finalize time: see test_H03_revocationAfterProposalStopsFinalize.)
    function test_H03_revokedOrRotatedEvidenceNotCountedAtPropose() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        vm.startPrank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false); // revoke
        registry.configureSource(subject, SOURCE_B, signerD, true); // rotate
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, OFFLINE);
    }

    /// Boundary: evidence observed in the same second as the source's (re)configuration is not
    /// counted (`observedAt > activeSince` is strict); one second later it is.
    function test_H03_activeSinceBoundaryIsExclusive() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_C, signerD, true); // activeSince = now
        assertEq(registry.getSource(subject, SOURCE_C).activeSince, _now());
        _submit(keyD, SOURCE_C, OFFLINE); // observedAt == activeSince

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);

        _skip(1);
        _submit(keyD, SOURCE_C, OFFLINE);
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        assertEq(_proposal(pid).participants, 2);
    }

    /// H-02b (pass 2: after a dismissed challenge a proposal finalized >100 s after all of its
    /// evidence expired). v1: finalize re-checks the evidence, so lapsed evidence no longer counts.
    function test_H02b_dismissalCannotFinalizeOnExpiredEvidence() public {
        bytes32 pid = _proposeWithTwo(OFFLINE); // evidence valid until proposedAt + 90
        uint64 evidenceValidUntil = _now() + VALIDITY;
        _warp(_proposal(pid).challengeDeadline - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(_proposal(pid).challengedAt + RESOLUTION);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        _warp(_proposal(pid).expiresAt);
        assertGt(_now(), evidenceValidUntil + 100);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }

    /// H-03 (pass 2: revoking or rotating a counted source after the proposal did not stop it).
    /// v1: finalize re-checks signer and activeSince, so revoked and rotated keys no longer count.
    function test_H03_revocationAfterProposalStopsFinalize() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.startPrank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false); // compromised key revoked
        registry.configureSource(subject, SOURCE_B, signerD, true); // compromised key rotated
        vm.stopPrank();
        _skip(CHALLENGE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }

    // ------------------------------------------------------------------ H-04

    /// H-04 (pass 1: a front-runner took a caller-chosen subjectId). v1: id = f(chain, registry, creator, salt).
    function test_H04_subjectIdCannotBeSquatted() public {
        vm.prank(stranger);
        bytes32 squat = registry.createSubject(SALT, POLICY, keccak256("metadata"));
        assertTrue(squat != subject);
        assertEq(registry.getSubject(subject).creator, creator);
        assertEq(squat, registry.computeSubjectId(stranger, SALT));

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SubjectAlreadyExists.selector, subject));
        registry.createSubject(SALT, POLICY, bytes32(0));
    }

    // ------------------------------------------------------------------ M-*

    /// M-01 (pass 1: `challengePeriod = 0` finalized in the proposal's block). Zero is rejected now.
    function test_M01_zeroChallengePeriodRejected() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.challengePeriod = 0;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("ZERO-WINDOW"), c);
    }

    /// M-01 (pass 2: one-second windows and a challenge period longer than the evidence TTL were
    /// accepted). v1: challengePeriod >= 60 s and evidenceTTL >= challengePeriod.
    function test_M01_shortOrInvertedWindowsRejected() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.challengePeriod = 1;
        c.resolutionTimeout = 1;
        c.evidenceTTL = 1;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("ONE-SECOND"), c);

        c = _config(2, 2, 6_000);
        c.evidenceTTL = 60;
        c.challengePeriod = 30 days;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("WINDOW-GT-TTL"), c);
    }

    /// M-04 (pass 1: finalize ignored `subject.active`).
    function test_M04_finalizeRequiresActiveSubject() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        registry.setSubjectActive(subject, false);
        _skip(CHALLENGE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotActive.selector, subject));
        engine.finalize(pid);
    }

    /// M-06 (pass 1: the verifier only saw subjectId, proposalId and evidenceRoot).
    /// v1 passes fromState, toState and the evidence ids.
    function test_M06_verifierSeesTargetState() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        TargetVerifier v = new TargetVerifier(OFFLINE);
        c.verifier = address(v);
        bytes32 s = _freshSubject(c);

        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        engine.proposeTransition(s, OFFLINE);

        _skip(1);
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.VerifierRejected.selector, address(v)));
        engine.proposeTransition(s, HEALTHY);
    }

    /// M-07 (pass 1: registry owner and resolver could not be rotated, no subject migration).
    function test_M07_ownerAndResolverRotate() public {
        registry.transferOwnership(stranger);
        vm.prank(stranger);
        registry.acceptOwnership();
        assertEq(registry.owner(), stranger);

        address resolver2 = makeAddr("resolver2");
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.previousPolicyId = POLICY;
        c.resolver = resolver2;
        bytes32 v2 = keccak256("POLICY_V2_NEW_RESOLVER");
        vm.prank(stranger);
        registry.registerPolicy(v2, c);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2);

        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedResolver.selector, resolver));
        engine.dismissChallenge(pid);
        vm.prank(resolver2);
        engine.dismissChallenge(pid);
    }

    /// M-09 (pass 1: one key under two sourceIds met a two-source quorum alone).
    function test_M09_signerBoundToOneActiveSource() public {
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SignerAlreadyBound.selector, signerA, SOURCE_A));
        registry.configureSource(subject, SOURCE_D, signerA, true);
    }

    /// M-02 (pass 1/2: one global sequential nonce per signer; an unlandable item on one subject
    /// stalled the signer's later items on every subject). v1: the nonce is signer-chosen and
    /// unordered, so the later item lands on its own.
    function test_M02_unlandableItemDoesNotStallOtherSubjects() public {
        vm.startPrank(stranger);
        bytes32 other = registry.createSubject(keccak256("other"), POLICY, bytes32(0));
        registry.configureSource(other, SOURCE_A, signerA, true);
        vm.stopPrank();
        _skip(1);

        (bytes32 h1, uint64 o1, uint64 u1, bytes memory s1) = _presign(keyA, other, SOURCE_A, OFFLINE, 60, 0);
        (bytes32 h2, uint64 o2, uint64 u2, bytes memory s2) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, 1);

        vm.prank(stranger);
        registry.setSubjectActive(other, false);

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.SubjectNotActive.selector, other));
        evidence.submitEvidence(other, SOURCE_A, h1, OFFLINE, o1, u1, 0, s1);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h2, OFFLINE, o2, u2, 1, s2);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id);
    }

    /// M-02, time variant: a relayer that delays one short-lived item past its validUntil no longer
    /// stalls everything signed after it.
    function test_M02_expiredItemDoesNotStallLaterItems() public {
        (bytes32 h1, uint64 o1, uint64 u1, bytes memory s1) = _presign(keyA, subject, SOURCE_A, OFFLINE, 5, 0);
        _skip(1);
        (bytes32 h2, uint64 o2, uint64 u2, bytes memory s2) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, 1);

        _skip(10);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, o1, u1));
        evidence.submitEvidence(subject, SOURCE_A, h1, OFFLINE, o1, u1, 0, s1);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h2, OFFLINE, o2, u2, 1, s2);
        assertEq(evidence.latestEvidenceId(subject, SOURCE_A), id);
    }

    /// M-03 (relaying an item someone already relayed reverted, breaking submit-and-propose
    /// bundles). v1: the second relay returns the existing id with no state change.
    function test_M03_duplicateRelayIsIdempotent() public {
        (bytes32 h, uint64 o, uint64 u, bytes memory sig) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, 0);
        vm.prank(stranger); // front-runner copies the item from the mempool
        bytes32 first = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 0, sig);
        vm.recordLogs();
        bytes32 second = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 0, sig);
        assertEq(second, first);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    // ------------------------------------------------------------------ L-*

    /// L-01 (pass 1: an EOA verifier bricked the policy). Rejected at registration now.
    function test_L01_eoaVerifierRejected() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.verifier = makeAddr("eoa");
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("EOA-VERIFIER"), c);
    }

    /// L-02 (pass 1: `minEvidence > 32` accepted, `minSources` check dead).
    function test_L02_unsatisfiablePolicyRejected() public {
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("SEVENTEEN"), _config(17, 2, 6_000));
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("QUORUM-GT-PARTICIPANTS"), _config(2, 3, 6_000));
    }

    /// L-03 (pass 1: a 160 KB return bomb added +140,612 gas). v1 copies 32 bytes and rejects any
    /// returndata that is not exactly one word. The remaining delta is the verifier's own memory
    /// expansion, paid inside its 150k budget.
    function test_L03_returnBombCostBounded() public {
        uint256 baseline = _rejectedProposeGas(address(new FalseVerifier()));
        uint256 bombed = _rejectedProposeGas(address(new BigReturnBombVerifier()));
        emit log_named_uint("propose gas, 32-byte false", baseline);
        emit log_named_uint("propose gas, 160 KB bomb", bombed);
        emit log_named_uint("delta", bombed - baseline);
        assertLt(bombed - baseline, 80_000, "engine copied returndata");
    }

    function _rejectedProposeGas(address verifier) private returns (uint256 used) {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.verifier = verifier;
        bytes32 s = _freshSubject(c);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        uint256 before = gasleft();
        (bool ok, bytes memory ret) =
            address(engine).call(abi.encodeCall(IArkStateEngine.proposeTransition, (s, OFFLINE)));
        used = before - gasleft();
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(IArkStateEngine.VerifierRejected.selector, verifier));
    }

    /// L-04 (pass 1: losing proposals stayed Pending forever).
    function test_L04_supersededProposalClosesOut() public {
        bytes32 p1 = _proposeWithTwo(OFFLINE);
        _skip(1);
        _submit(keyC, SOURCE_C, OFFLINE);
        bytes32 p2 = engine.proposeTransition(subject, OFFLINE);
        _warp(_proposal(p2).challengeDeadline);
        engine.finalize(p1);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.StaleProposal.selector, p2));
        engine.finalize(p2);
        engine.expireProposal(p2);
        assertEq(uint8(_status(p2)), uint8(IArkStateEngine.ProposalStatus.Expired));
    }

    /// L-05 (pass 1: engine did not check that evidence and registry belong together).
    function test_L05_engineRejectsMiswiredModules() public {
        ArkRegistry other = new ArkRegistry(owner);
        vm.expectRevert(IArkStateEngine.InvalidModule.selector);
        new ArkStateEngine(address(other), address(evidence));
    }

    /// L-09 (pass 1: the source set could not be read on-chain).
    function test_L09_sourceSetReadable() public view {
        IArkRegistry.SourceInfo[] memory infos = registry.getSubjectSources(subject);
        assertEq(infos.length, 3);
        assertEq(infos[2].sourceId, SOURCE_C);
        assertEq(infos[2].signer, signerC);
        assertTrue(infos[2].active);
        assertEq(registry.sourceOfSigner(subject, signerB), SOURCE_B);
        assertEq(registry.getSource(subject, SOURCE_A).signer, signerA);
    }

    // ------------------------------------------------------------------ I-*

    /// I-01 (pass 1 hypothesis): a verifier that fails open *cheaply* when starved. The guard
    /// before the staticcall means no caller-chosen gas limit can make it approve.
    function test_I01_cheapFailOpenVerifierCannotBeStarved() public {
        CheapFailOpenVerifier v = new CheapFailOpenVerifier();
        bytes32[] memory none = new bytes32[](0);
        // Sanity: the verifier really fails open when starved, and rejects with its full budget.
        assertTrue(IArkVerifier(address(v)).verify{gas: 90_000}(0, 0, 0, 0, none));
        assertFalse(IArkVerifier(address(v)).verify{gas: 150_000}(0, 0, 0, 0, none));

        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.verifier = address(v);
        bytes32 s = _freshSubject(c);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        bytes memory data = abi.encodeCall(IArkStateEngine.proposeTransition, (s, OFFLINE));

        uint256 successes;
        uint256 insufficient;
        uint256 rejected;
        for (uint256 gasLimit = 100_000; gasLimit <= 900_000; gasLimit += 2_500) {
            (bool ok, bytes memory ret) = address(engine).call{gas: gasLimit}(data);
            if (ok) {
                ++successes;
            } else if (ret.length >= 4 && bytes4(ret) == IArkStateEngine.InsufficientGasForVerifier.selector) {
                ++insufficient;
            } else if (ret.length >= 4 && bytes4(ret) == IArkStateEngine.VerifierRejected.selector) {
                ++rejected;
            }
        }
        emit log_named_uint("insufficient-gas reverts", insufficient);
        emit log_named_uint("verifier rejections", rejected);
        assertEq(successes, 0, "starved verifier approved a proposal");
        assertGt(insufficient, 0);
        assertGt(rejected, 0);
    }

    /// I-02 (pass 1: v in {0,1} was normalized). v1 accepts only 27/28.
    function test_I02_nonCanonicalVRejected() public {
        uint64 observedAt = _now();
        uint64 validUntil = observedAt + 60;
        bytes32 h = keccak256("payload");
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0);
        uint8 v = uint8(sig[64]) - 27;
        sig[64] = bytes1(v);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureV.selector, v));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, observedAt, validUntil, 0, sig);
    }

    /// I-03: the on-chain digest matches an independent EIP-712 implementation (Foundry cheatcode).
    function test_I03_eip712DigestMatchesStandard() public view {
        string memory json = string.concat(
            '{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},',
            '{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],',
            '"Evidence":[{"name":"subjectId","type":"bytes32"},{"name":"sourceId","type":"bytes32"},',
            '{"name":"evidenceHash","type":"bytes32"},{"name":"outcome","type":"bytes32"},',
            '{"name":"observedAt","type":"uint64"},{"name":"validUntil","type":"uint64"},',
            '{"name":"nonce","type":"uint256"}]},"primaryType":"Evidence",',
            '"domain":{"name":"ARK Protocol","version":"1","chainId":',
            vm.toString(block.chainid),
            ',"verifyingContract":"',
            vm.toString(address(evidence)),
            '"},"message":{"subjectId":"',
            vm.toString(subject),
            '","sourceId":"',
            vm.toString(SOURCE_A),
            '","evidenceHash":"',
            vm.toString(keccak256("payload")),
            '","outcome":"',
            vm.toString(OFFLINE),
            '","observedAt":1000,"validUntil":1090,"nonce":7}}'
        );
        bytes32 expected = IVmEip712(address(vm)).eip712HashTypedData(json);
        assertEq(evidence.hashEvidence(subject, SOURCE_A, keccak256("payload"), OFFLINE, 1000, 1090, 7), expected);
    }

    /// I-09 (pass 1: outcomes outside the schema were stored).
    function test_I09_outcomeMustBeSchemaState() public {
        bytes32 bogus = keccak256("BOGUS");
        uint64 observedAt = _now();
        bytes memory sig = _signEvidence(keyA, subject, SOURCE_A, keccak256("p"), bogus, observedAt, observedAt + 60, 0);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidOutcome.selector, bogus));
        evidence.submitEvidence(subject, SOURCE_A, keccak256("p"), bogus, observedAt, observedAt + 60, 0, sig);
    }

    // ------------------------------------------------------------------ N-*

    /// N-01 (pass 2: 2 colluding sources out of 5 reported first after a transition and finalized a
    /// proposal the full source set rejected one second later). v1, two independent fixes:
    /// finalize re-aggregates, so the later dissent blocks the snapshot proposal.
    function test_N01_laterDissentBlocksTheSnapshotAtFinalize() public {
        bytes32 s = _subjectWithPolicy(keccak256("P-3-2-6000"), _config(3, 2, 6_000), keccak256("n01"));
        bytes32 attack = _n01Attack(s);
        assertEq(_proposal(attack).participants, 3);
        assertEq(_proposal(attack).agreeing, 2); // the snapshot itself still passes at propose

        // D and E report HEALTHY one second later, well inside the challenge window.
        _skip(1);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);

        _warp(_proposal(attack).challengeDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 5, 6_000));
        engine.finalize(attack);
        assertEq(engine.getState(s).currentState, HEALTHY);
    }

    /// N-01 with minParticipationBps: a policy that requires 80% of the active sources to have
    /// reported rejects the 3-of-5 snapshot at propose time, even if D and E never report.
    function test_N01_participationShareRejectsTheSnapshot() public {
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.minParticipationBps = 8_000;
        bytes32 s = _subjectWithPolicy(keccak256("P-3-2-6000-80"), c, keccak256("n01-share"));
        _addDE(s);
        _n01Healthy(s);

        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        vm.expectRevert(
            abi.encodeWithSelector(IArkStateEngine.InsufficientParticipationShare.selector, 3, 5, uint16(8_000))
        );
        engine.proposeTransition(s, OFFLINE);
    }

    /// All five monitors report HEALTHY and the subject finalizes HEALTHY.
    function _n01Healthy(bytes32 s) private {
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);
        bytes32 p0 = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p0);
    }

    /// First second after the transition: colluding A and B report OFFLINE, honest C reports
    /// HEALTHY, D and E have not reported yet. Returns the OFFLINE snapshot proposal.
    function _n01Attack(bytes32 s) private returns (bytes32) {
        _addDE(s);
        _n01Healthy(s);
        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        return engine.proposeTransition(s, OFFLINE);
    }

    /// N-02 (pass 2: a stale proposal finalized after its sources flipped and erased the newer
    /// evidence). v1: finalize re-aggregates, so the stale proposal fails and the newer one wins.
    function test_N02_staleProposalCannotFinalizeAfterFlip() public {
        bytes32 p1 = _proposeWithTwo(OFFLINE); // t=1010, deadline 1070
        _warp(_proposal(p1).challengeDeadline + 1); // nobody finalized; the API recovered

        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, HEALTHY);
        _submit(keyC, SOURCE_C, HEALTHY);
        bytes32 p2 = engine.proposeTransition(subject, HEALTHY); // 3/3 agree

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 0, 2));
        engine.finalize(p1);

        _warp(_proposal(p2).challengeDeadline);
        engine.finalize(p2);
        assertEq(engine.getState(subject).currentState, HEALTHY);
    }

    /// N-03 (pass 2: an allied source pre-empted the single challenge slot with a junk challenge;
    /// after its dismissal the proposal was final at once and everyone else was locked out).
    /// v1: the dismissal keeps the original window and every other stakeholder can still challenge.
    function test_N03_alliedChallengeCannotPreemptTheWindow() public {
        bytes32 pid = _proposeWithTwo(OFFLINE); // A and B agree
        uint64 originalDeadline = _proposal(pid).challengeDeadline;
        _skip(1);

        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk"));
        vm.prank(resolver);
        engine.dismissChallenge(pid); // dismissing a junk challenge is the right call

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, originalDeadline));
        engine.finalize(pid);

        // The honest dissenter still gets its challenge, and the resolver can rule on it.
        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }

    /// N-06 (pass 2: the resolver challenged and then upheld its own challenge). v1: the resolver
    /// is not a challenger.
    function test_N06_resolverCannotChallenge() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.prank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, resolver));
        engine.challenge(pid, REASON);
    }

    /// N-09 (pass 2: `resolveChallenge(id, true)` meant "reject", the reverse of v0). v1: two
    /// explicit functions; neither takes a boolean.
    function test_N09_resolutionIsExplicit() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Pending));

        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));

        // The pass-1/v1-candidate boolean entry point is gone.
        (bool ok,) = address(engine).call(abi.encodeWithSignature("resolveChallenge(bytes32,bool)", pid, false));
        assertFalse(ok);
    }
}
