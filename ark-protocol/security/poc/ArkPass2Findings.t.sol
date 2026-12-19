// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 2: PoCs for findings that are open on the ABI v1 candidate (base 4dba7fb).
// Each test PASSES WHILE THE ISSUE IS PRESENT. When a fix lands, the matching test is expected to
// fail; then turn it into a regression test (expect revert) instead of "repairing" it.
// Finding ids (N-xx, and pass-1 ids still open) refer to security/review-pass2.md.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {ArkPass2Base} from "./ArkPass2Base.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkPass2FindingsTest is ArkPass2Base {
    // ------------------------------------------------------------------ N-01

    /// N-01: the agreement denominator is "fresh evidence at the moment of proposing", and every
    /// finalized transition resets it to zero. 2 colluding sources out of 5 report first after a
    /// transition and get a proposal through that the full source set rejects one second later.
    /// Policy (3, 2, 6000): at least 3 participants, 2 agreeing, 60%.
    function test_N01_minorityWinsTheSnapshotAfterATransition() public {
        bytes32 s = _subjectWithPolicy(keccak256("P-3-2-6000"), _config(3, 2, 6_000), keccak256("n01"));
        _addDE(s);

        // Version 1: all five monitors report HEALTHY.
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);
        bytes32 p0 = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p0);

        // First second after the transition: A and B (colluding) report OFFLINE; honest C happens
        // to report HEALTHY in the same second. D and E have not reported since the transition.
        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 attack = engine.proposeTransition(s, OFFLINE);
        assertEq(_proposal(attack).participants, 3);
        assertEq(_proposal(attack).agreeing, 2); // 6666 bps >= 6000

        // D and E report HEALTHY one second later, well inside the challenge window.
        _skip(1);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);

        // The same rule over the evidence that exists now rejects OFFLINE...
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 5, 6_000));
        engine.proposeTransition(s, OFFLINE);

        // ...but the snapshot proposal ignores the later dissent and finalizes unless a stakeholder
        // challenges and the resolver upholds.
        _warp(_proposal(attack).challengeDeadline);
        engine.finalize(attack);
        assertEq(engine.getState(s).currentState, OFFLINE);
    }

    // ------------------------------------------------------------------ N-02

    /// N-02: finalize does not re-check the evidence. A proposal whose sources have since flipped
    /// still finalizes anywhere in [challengeDeadline, expiresAt]. An older proposal always has the
    /// earlier deadline, so it wins the race; and because `lastTransitionAt` is the finalize time,
    /// it also erases the newer evidence that contradicted it.
    function test_N02_staleProposalFinalizesAndErasesNewerEvidence() public {
        bytes32 p1 = _proposeWithTwo(OFFLINE); // t=1010, deadline 1070
        _warp(_proposal(p1).challengeDeadline + 1); // nobody finalized; the API recovered

        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, HEALTHY);
        _submit(keyC, SOURCE_C, HEALTHY);
        bytes32 p2 = engine.proposeTransition(subject, HEALTHY); // 3/3 agree

        // Anyone finalizes the stale OFFLINE proposal in the same second.
        vm.prank(stranger);
        engine.finalize(p1);
        assertEq(engine.getState(subject).currentState, OFFLINE);

        // All three HEALTHY observations are now at the floor and must be re-attested.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, HEALTHY);

        _warp(_proposal(p2).challengeDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.StaleProposal.selector, p2));
        engine.finalize(p2);
    }

    // ------------------------------------------------------------------ N-03

    /// N-03: the single challenge slot can be pre-empted. An agreeing source (allied with the
    /// proposer) challenges at once with a junk reason; the resolver correctly dismisses it; the
    /// proposal becomes final immediately and every other stakeholder is locked out.
    function test_N03_alliedChallengePreemptsTheWindow() public {
        bytes32 pid = _proposeWithTwo(OFFLINE); // A and B agree
        uint64 originalDeadline = _proposal(pid).challengeDeadline;
        _skip(1);

        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk"));
        vm.prank(resolver);
        engine.resolveChallenge(pid, false); // dismissing a junk challenge is the right call

        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid));
        engine.challenge(pid, REASON);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid));
        engine.challenge(pid, REASON);

        engine.finalize(pid);
        assertLt(_now(), originalDeadline - 20); // finalized ~59 s before the original deadline
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    // ------------------------------------------------------------------ N-04

    /// N-04: while the resolver is silent, one active source signer (here the outvoted C) turns every
    /// proposal into Expired(ResolverTimeout). The expired snapshot can never be re-proposed, so each
    /// round needs fresh evidence. The creator's remedy is to deactivate the source.
    function test_N04_singleSourceVetoWhileResolverSilent() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.prank(signerC);
        engine.challenge(pid, REASON);
        _skip(RESOLUTION + 1);
        engine.expireProposal(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Expired));

        // The same evidence snapshot is burned.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalAlreadyExists.selector, pid));
        engine.proposeTransition(subject, OFFLINE);

        // One fresh observation from any source makes a new id; C vetoes again.
        _submit(keyA, SOURCE_A, OFFLINE);
        bytes32 pid2 = engine.proposeTransition(subject, OFFLINE);
        vm.prank(signerC);
        engine.challenge(pid2, REASON);
        _skip(RESOLUTION + 1);
        engine.expireProposal(pid2);
        assertEq(engine.getState(subject).version, 0);

        // Recovery: the creator deactivates C, which removes its right to challenge.
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_C, signerC, false);
        _skip(1);
        bytes32 pid3 = _proposeWithTwo(OFFLINE);
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, signerC));
        engine.challenge(pid3, REASON);
    }

    // ------------------------------------------------------------------ N-05

    /// N-05: honest third parties cannot challenge: a watchtower or consumer, the proposer itself,
    /// and a source signer that was just rotated out.
    function test_N05_thirdPartiesCannotChallenge() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        address watchtower = makeAddr("watchtower");
        address proposer = makeAddr("proposer");
        vm.prank(proposer);
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_C, signerD, true); // C's operator rotated out

        address[3] memory outsiders = [watchtower, proposer, signerC];
        for (uint256 i; i < outsiders.length; ++i) {
            vm.prank(outsiders[i]);
            vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, outsiders[i]));
            engine.challenge(pid, REASON);
        }
    }

    // ------------------------------------------------------------------ N-06

    /// N-06: the resolver alone can veto any proposal: it may challenge, then uphold its own
    /// challenge. The rejected snapshot is burned.
    function test_N06_resolverAloneCanVeto() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.startPrank(resolver);
        engine.challenge(pid, REASON);
        engine.resolveChallenge(pid, true);
        vm.stopPrank();
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalAlreadyExists.selector, pid));
        engine.proposeTransition(subject, OFFLINE);
    }

    // ------------------------------------------------------------------ N-07

    /// N-07 (negative result): deterministic proposal ids are not a griefing lever. A front-runner
    /// can only create the exact proposal the honest caller would have created; the honest call
    /// reverts, which matters only for atomic bundles.
    function test_N07_frontRunCreatesTheSameProposal() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY);

        vm.prank(stranger);
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalAlreadyExists.selector, pid));
        engine.proposeTransition(subject, OFFLINE);

        IArkStateEngine.Proposal memory p = _proposal(pid);
        assertEq(p.participants, 3); // includes C's dissent: the front-runner could not drop it
        assertEq(p.agreeing, 2);
        assertEq(p.proposer, stranger); // the only field the front-runner controls

        // The opposite target on the same snapshot cannot pass (minAgreementBps > 5000).
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 1, 2));
        engine.proposeTransition(subject, HEALTHY);
    }

    // ------------------------------------------------------------------ N-08

    /// N-08: the 16-source cap counts every sourceId ever configured. Deactivated sources keep
    /// their slot, so a long-lived subject must recycle old sourceIds for new operators.
    function test_N08_sourceCapNeverShrinks() public {
        vm.startPrank(creator);
        for (uint256 i = 3; i < 16; ++i) {
            registry.configureSource(subject, bytes32(i), vm.addr(0x1000 + i), true);
        }
        registry.configureSource(subject, SOURCE_C, signerC, false); // retire C

        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.TooManySources.selector, 16));
        registry.configureSource(subject, SOURCE_D, signerD, true);

        // Only way forward: reuse the retired id "monitor-c" for an unrelated operator.
        registry.configureSource(subject, SOURCE_C, signerD, true);
        vm.stopPrank();
        assertEq(registry.getSubjectSources(subject).length, 16);
        assertEq(registry.sourceOfSigner(subject, signerD), SOURCE_C);
    }

    // ----------------------------------------------------- pass-1 ids still open

    /// H-02b (partially fixed): after a dismissed challenge, `expiresAt = resolvedAt + evidenceTTL`,
    /// so a proposal can finalize long after all of its evidence expired.
    function test_H02b_dismissalFinalizesAfterEvidenceExpiry() public {
        bytes32 pid = _proposeWithTwo(OFFLINE); // evidence valid until 1100
        uint64 evidenceValidUntil = _now() + VALIDITY;
        _warp(_proposal(pid).challengeDeadline - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(_proposal(pid).challengedAt + RESOLUTION);
        vm.prank(resolver);
        engine.resolveChallenge(pid, false);

        _warp(_proposal(pid).expiresAt);
        assertGt(_now(), evidenceValidUntil + 100);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// H-03 (partially fixed): revoking or rotating a counted source after the proposal exists
    /// does not stop it from finalizing. The creator must challenge before the deadline.
    function test_H03_revocationAfterProposalDoesNotStopFinalize() public {
        bytes32 pid = _proposeWithTwo(OFFLINE);
        vm.startPrank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false); // compromised key revoked
        registry.configureSource(subject, SOURCE_B, signerD, true); // compromised key rotated
        vm.stopPrank();
        _skip(CHALLENGE);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// M-01 (partially fixed): 1-second windows are accepted, and a challenge period longer than the
    /// evidence TTL is accepted.
    function test_M01_oneSecondWindowsAccepted() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.challengePeriod = 1;
        c.resolutionTimeout = 1;
        c.evidenceTTL = 1;
        registry.registerPolicy(keccak256("ONE-SECOND"), c);

        c = _config(2, 2, 6_000);
        c.evidenceTTL = 60;
        c.challengePeriod = 30 days;
        registry.registerPolicy(keccak256("WINDOW-GT-TTL"), c);
    }

    /// M-02 (open): one global sequential nonce per signer. A signed item that becomes unlandable on
    /// one subject (here: that subject's creator deactivates it) stalls the signer's later items on
    /// every other subject until the signer re-signs the stuck nonce.
    function test_M02_nonceHeadOfLineAcrossSubjects() public {
        // Another creator's subject that monitor A also serves.
        vm.startPrank(stranger);
        bytes32 other = registry.createSubject(keccak256("other"), POLICY, bytes32(0));
        registry.configureSource(other, SOURCE_A, signerA, true);
        vm.stopPrank();
        _skip(1);

        uint256 n = evidence.nonces(signerA);
        (bytes32 h1, uint64 o1, uint64 u1, bytes memory s1) = _presign(keyA, other, SOURCE_A, OFFLINE, 60, n);
        (bytes32 h2, uint64 o2, uint64 u2, bytes memory s2) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, n + 1);

        vm.prank(stranger);
        registry.setSubjectActive(other, false);

        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.SubjectNotActive.selector, other));
        evidence.submitEvidence(other, SOURCE_A, h1, OFFLINE, o1, u1, n, s1);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidNonce.selector, signerA, n, n + 1));
        evidence.submitEvidence(subject, SOURCE_A, h2, OFFLINE, o2, u2, n + 1, s2);
    }

    /// M-02 (open), time variant: a relayer that delays one short-lived item past its validUntil
    /// stalls everything signed after it.
    function test_M02_expiredItemStallsLaterNonces() public {
        uint256 n = evidence.nonces(signerA);
        (bytes32 h1, uint64 o1, uint64 u1, bytes memory s1) = _presign(keyA, subject, SOURCE_A, OFFLINE, 5, n);
        _skip(1);
        (bytes32 h2, uint64 o2, uint64 u2, bytes memory s2) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, n + 1);

        _skip(10);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, o1, u1));
        evidence.submitEvidence(subject, SOURCE_A, h1, OFFLINE, o1, u1, n, s1);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidNonce.selector, signerA, n, n + 1));
        evidence.submitEvidence(subject, SOURCE_A, h2, OFFLINE, o2, u2, n + 1, s2);
    }

    /// M-03 (open, impact reduced): relaying an item someone already relayed reverts instead of
    /// returning the existing id, so a copied item breaks submit-and-propose bundles.
    function test_M03_duplicateRelayReverts() public {
        uint256 n = evidence.nonces(signerA);
        (bytes32 h, uint64 o, uint64 u, bytes memory sig) = _presign(keyA, subject, SOURCE_A, OFFLINE, 60, n);
        vm.prank(stranger); // front-runner copies the item from the mempool
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, n, sig);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.StaleObservation.selector, o, o));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, n, sig);
    }
}
