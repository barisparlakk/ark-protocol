// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 3: PoCs for findings on core hardening round 2 (base eb7eb72).
// Each test PASSES WHILE THE ISSUE IS PRESENT. When a fix lands, the matching test is expected to
// fail; then turn it into a regression test instead of "repairing" it.
// Finding ids (P3-xx) refer to security/review-pass3.md.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {ArkPass2Base} from "./ArkPass2Base.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkPass3FindingsTest is ArkPass2Base {
    // ----------------------------------------------------------------- P3-01

    /// P3-01: a Pending proposal whose finalize re-check failed stays Pending until `expiresAt`
    /// (up to 30 days), while its challenge window closed permanently at `originalDeadline`.
    /// Brand-new evidence submitted hours or days later finalizes through that dormant proposal in
    /// the same block, bypassing `challengePeriod` completely (0-second challenge window), even
    /// with `minParticipationBps = 10_000`.
    function test_P3_01_dormantProposalBypassesChallengeWindow() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.minParticipationBps = 10_000; // 100% participation required
        c.evidenceTTL = 1 days; // well within MAX_DURATION (30 days)
        bytes32 s = _subjectWithPolicy(keccak256("P3-01-POLICY"), c, keccak256("p3-01"));

        // Move subject into its normal resting state: HEALTHY (version 1).
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 pHealthy = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(pHealthy);
        assertEq(engine.getState(s).currentState, HEALTHY);

        // A transient blip produces a HEALTHY -> OFFLINE proposal.
        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, OFFLINE);
        bytes32 dormant = engine.proposeTransition(s, OFFLINE);
        uint64 originalDeadline = _proposal(dormant).challengeDeadline;
        bytes32 proposeRoot = _proposal(dormant).evidenceRoot;

        // 10 seconds later the blip resolves: all sources report HEALTHY. Because the subject is
        // already HEALTHY, no transition happens and `dormant` is never superseded. Stakeholders
        // see that finalize re-check now blocks `dormant`, so nobody challenges it.
        _skip(10);
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);

        _warp(originalDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 0, 2));
        engine.finalize(dormant);
        assertEq(uint8(_status(dormant)), uint8(IArkStateEngine.ProposalStatus.Pending));

        // 20 hours later (still inside expiresAt = originalDeadline + 1 day), brand-new evidence
        // arrives and finalizes in the exact same second with 0 seconds of challenge window.
        _skip(20 hours);
        bytes32 aNew = _submitFor(s, keyA, SOURCE_A, OFFLINE);
        bytes32 bNew = _submitFor(s, keyB, SOURCE_B, OFFLINE);
        bytes32 cNew = _submitFor(s, keyC, SOURCE_C, OFFLINE);
        bytes32 newRoot = keccak256(abi.encode(_ids(aNew, bNew, cNew)));
        assertTrue(newRoot != proposeRoot);

        // Stakeholders cannot challenge the brand-new evidence: the window closed 20 hours ago.
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, originalDeadline));
        engine.challenge(dormant, REASON);

        // Same-block instant finalization of brand-new evidence (0-second challenge window).
        engine.finalize(dormant);
        assertEq(engine.getState(s).currentState, OFFLINE);
        assertEq(engine.getState(s).version, 2);
    }

    /// P3-01 (minority lapse-timing variant): even when `minParticipationBps` is set (here 60%,
    /// so `minParticipationBps * minAgreementBps = 36% <= 50%`), a colluding minority (2 of 5)
    /// whose proposal was blocked by honest dissent at `challengeDeadline` can wait inside
    /// `[challengeDeadline, expiresAt]` for a 1-second lapse in two honest sources' evidence and
    /// finalize immediately without a new challenge window.
    function test_P3_01b_minorityFinalizesDuringHonestEvidenceLapse() public {
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.minParticipationBps = 6_000; // requires 3 of 5 active sources
        bytes32 s = _subjectWithPolicy(keccak256("P3-01B-POLICY"), c, keccak256("p3-01b"));
        _addDE(s);

        // All 5 report HEALTHY and finalize HEALTHY.
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);
        bytes32 p0 = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p0);

        // Right after transition: colluding A & B report OFFLINE, honest C reports HEALTHY; D & E
        // have not reported yet. 3/5 = 60% participation, 2/3 = 66.66% agreement -> proposal passes.
        _skip(1);
        uint64 tPropose = _now();
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 attack = engine.proposeTransition(s, OFFLINE);

        // D and E report HEALTHY 1 second later (validUntil = tPropose + 1 + VALIDITY = tPropose + 91).
        _skip(1);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);

        // At challengeDeadline (tPropose + 60), honest dissent blocks the proposal.
        _warp(_proposal(attack).challengeDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 5, 6_000));
        engine.finalize(attack);

        // Colluders A & B refresh OFFLINE and C refreshes HEALTHY at tPropose + 90.
        _warp(tPropose + VALIDITY);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);

        // 1 second after D & E's reports lapse (tPropose + 92 <= expiresAt = tPropose + 180),
        // before D & E's next heartbeat lands, the 2-of-5 minority finalizes OFFLINE.
        _warp(tPropose + VALIDITY + 2);
        assertLe(_now(), _proposal(attack).expiresAt);
        engine.finalize(attack);
        assertEq(engine.getState(s).currentState, OFFLINE);
    }

    // ----------------------------------------------------------------- P3-02

    /// P3-02: residual N-03 bypass. While a proposal is `Challenged`, no other stakeholder may
    /// challenge, yet `originalDeadline` keeps ticking. Using the default policy (challengePeriod
    /// 60s, resolutionTimeout 60s), an allied source challenges in the proposal's own second with a
    /// junk reason; when the resolver takes its allowed timeout to dismiss, `originalDeadline` has
    /// passed and neither the creator nor honest sources ever had a single second to challenge.
    function test_P3_02_alliedChallengeLocksOutHonestStakeholders() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY); // honest dissent: 2/3 = 6666 bps still passes finalize re-check
        uint64 t0 = _now();
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        uint64 originalDeadline = _proposal(pid).challengeDeadline;
        assertEq(originalDeadline, t0 + CHALLENGE);

        // Colluding signerA claims the single active challenge slot immediately in the same second.
        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk"));

        // Honest stakeholders try to challenge during the window: blocked because status is Challenged.
        _skip(1);
        vm.prank(signerC);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, pid, IArkStateEngine.ProposalStatus.Challenged
            )
        );
        engine.challenge(pid, REASON);
        vm.prank(creator);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, pid, IArkStateEngine.ProposalStatus.Challenged
            )
        );
        engine.challenge(pid, REASON);

        // Resolver dismisses the junk challenge within its resolutionTimeout (at t0 + 60 = resolveBy).
        _warp(t0 + RESOLUTION);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        // Original deadline has already elapsed: honest stakeholders are permanently locked out.
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, originalDeadline));
        engine.challenge(pid, REASON);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, originalDeadline));
        engine.challenge(pid, REASON);

        // Finalize succeeds immediately; honest stakeholders never had 1 second to challenge.
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// P3-02 (chained variant): even when the resolver dismisses in half the challenge period
    /// (30s), the second colluding key (signerB) immediately takes the slot again, carrying
    /// `status == Challenged` across `originalDeadline` and locking out honest stakeholders.
    function test_P3_02b_chainedAlliedChallengesDefeatFastResolver() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY);
        uint64 t0 = _now();
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);
        uint64 originalDeadline = _proposal(pid).challengeDeadline;

        // Round 1: signerA challenges at t0; resolver dismisses quickly after 30s.
        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk-1"));
        _warp(t0 + 30);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        // Round 2: colluding signerB immediately re-challenges in the same block; resolver takes 30s.
        vm.prank(signerB);
        engine.challenge(pid, keccak256("junk-2"));
        _warp(t0 + 60);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        // Honest creator and signerC are locked out and the proposal finalizes immediately.
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, originalDeadline));
        engine.challenge(pid, REASON);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    // ----------------------------------------------------------------- P3-03

    /// P3-03: incomplete M-01/S3 validation. `registerPolicy` enforces `challengePeriod >= 60` and
    /// `evidenceTTL >= challengePeriod`, but still accepts `resolutionTimeout = 1`, giving an
    /// online resolver only 1 second before any single stakeholder challenge forces ResolverTimeout.
    function test_P3_03_oneSecondResolutionTimeoutAccepted() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.resolutionTimeout = 1;
        bytes32 s = _subjectWithPolicy(keccak256("P3-03-ONE-SEC-RES"), c, keccak256("p3-03"));
        assertEq(registry.getPolicy(keccak256("P3-03-ONE-SEC-RES")).resolutionTimeout, 1);

        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        bytes32 pid = engine.proposeTransition(s, OFFLINE);

        uint64 t = _now();
        vm.prank(signerC);
        engine.challenge(pid, REASON);

        // Two seconds later the resolver is already locked out and the proposal expires.
        _skip(2);
        vm.prank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ResolutionWindowClosed.selector, t + 1));
        engine.dismissChallenge(pid);
        engine.expireProposal(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Expired));
    }

    // ----------------------------------------------------------------- P3-04

    /// P3-04: idempotent `submitEvidence` checks the observation window and current policy TTL
    /// before checking `_records[evidenceId].exists`. Retrying an already-recorded item 1 second
    /// after `validUntil` or after a TTL-shortening migration reverts instead of returning its id.
    function test_P3_04_idempotentRelayRevertsAfterBoundaryOrMigration() public {
        (bytes32 h, uint64 o, uint64 u, bytes memory sig) = _presign(keyA, subject, SOURCE_A, OFFLINE, 90, 42);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig);
        assertTrue(evidence.getEvidence(id).exists);

        // Case 1: policy migrates to a shorter TTL (60s < span 90s); replaying the already-landed
        // item reverts EvidenceTTLExceeded instead of returning `id`.
        uint256 snap = vm.snapshotState();
        IArkRegistry.PolicyConfig memory v2 = _config(2, 2, 6_000);
        v2.previousPolicyId = POLICY;
        v2.evidenceTTL = 60;
        bytes32 v2Id = keccak256("P3-04-SHORT-TTL");
        registry.registerPolicy(v2Id, v2);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2Id);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.EvidenceTTLExceeded.selector, 90, 60));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig);
        vm.revertToState(snap);

        // Case 2: 1 second after `validUntil`; replaying the already-landed item reverts
        // InvalidObservationWindow instead of returning `id`.
        _warp(u + 1);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidObservationWindow.selector, o, u));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig);
    }
}
