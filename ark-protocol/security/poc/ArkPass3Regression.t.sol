// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 3: regression tests for pass-3 findings fixed without changing ABI v1.
// Each test replays the pass-3 attack and asserts that it now fails (revert or closed-out
// proposal). A failure here means a fix regressed.
// Finding ids (P3-xx) refer to security/review-pass3.md.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {ArkPass2Base} from "./ArkPass2Base.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkPass3RegressionTest is ArkPass2Base {
    // ----------------------------------------------------------------- P3-01

    /// P3-01: a dormant Pending proposal on a long-TTL policy can no longer linger for days and
    /// finalize brand-new evidence with a 0-second challenge window:
    /// (a) `expiresAt` is capped at `challengeDeadline + min(evidenceTTL, 1 hours)`, and
    /// (b) anyone can immediately expire a blocked Pending proposal at `challengeDeadline`.
    function test_P3_01_dormantProposalCannotBypassChallengeWindow() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.minParticipationBps = 10_000;
        c.evidenceTTL = 1 days;
        bytes32 s = _subjectWithPolicy(keccak256("P3-01-POLICY"), c, keccak256("p3-01"));

        // Move subject into HEALTHY (version 1).
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 pHealthy = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(pHealthy);
        assertEq(engine.getState(s).currentState, HEALTHY);

        // Transient blip creates a HEALTHY -> OFFLINE proposal.
        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, OFFLINE);
        bytes32 dormant = engine.proposeTransition(s, OFFLINE);
        uint64 originalDeadline = _proposal(dormant).challengeDeadline;
        uint64 expectedExpires = originalDeadline + 1 hours;
        assertEq(_proposal(dormant).expiresAt, expectedExpires);

        // Blip resolves 10 seconds later; all sources report HEALTHY.
        _skip(10);
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);

        _warp(originalDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 0, 2));
        engine.finalize(dormant);

        // Path A (grace cap): even if nobody calls expireProposal, 20 hours later brand-new
        // evidence cannot finalize through `dormant` because the 1-hour grace has elapsed.
        uint256 snap = vm.snapshotState();
        _skip(20 hours);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.FinalizationWindowElapsed.selector, expectedExpires));
        engine.finalize(dormant);
        assertEq(engine.getState(s).currentState, HEALTHY);
        vm.revertToState(snap);

        // Path B (permissionless expiry of blocked proposals): right at originalDeadline, anyone
        // can expire `dormant` so even 1 second later inside the 1-hour grace it cannot finalize.
        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(dormant, s, IArkStateEngine.ExpiryReason.FinalizationWindowElapsed);
        vm.prank(stranger);
        engine.expireProposal(dormant);
        assertEq(uint8(_status(dormant)), uint8(IArkStateEngine.ProposalStatus.Expired));

        _skip(1);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, OFFLINE);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, dormant, IArkStateEngine.ProposalStatus.Expired
            )
        );
        engine.finalize(dormant);
        assertEq(engine.getState(s).currentState, HEALTHY);
    }

    /// P3-01b mitigation: calling `expireProposal` at `challengeDeadline` while honest dissent
    /// blocks a minority proposal closes it permanently before honest evidence can lapse.
    function test_P3_01b_expireProposalClosesMinorityLapseWindow() public {
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.minParticipationBps = 6_000;
        bytes32 s = _subjectWithPolicy(keccak256("P3-01B-REG-POLICY"), c, keccak256("p3-01b-reg"));
        _addDE(s);

        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);
        bytes32 p0 = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p0);

        _skip(1);
        uint64 tPropose = _now();
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 attack = engine.proposeTransition(s, OFFLINE);

        _skip(1);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);

        // At challengeDeadline, honest dissent blocks `attack` and anyone expires it immediately.
        _warp(_proposal(attack).challengeDeadline);
        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(attack, s, IArkStateEngine.ExpiryReason.FinalizationWindowElapsed);
        vm.prank(stranger);
        engine.expireProposal(attack);

        // Even after D & E's reports lapse, the minority can no longer finalize `attack`.
        _warp(tPropose + VALIDITY);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _warp(tPropose + VALIDITY + 2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, attack, IArkStateEngine.ProposalStatus.Expired
            )
        );
        engine.finalize(attack);
        assertEq(engine.getState(s).currentState, HEALTHY);
    }

    // ----------------------------------------------------------------- P3-02

    /// P3-02: pausing the challenge clock while `Challenged` prevents an allied junk challenge
    /// from consuming honest stakeholders' challenge window even if the resolver takes its full
    /// `resolutionTimeout` to dismiss.
    function test_P3_02_alliedChallengeCannotLockOutHonestStakeholders() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY);
        uint64 t0 = _now();
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);

        // Colluding signerA claims the challenge slot in the proposal's own second.
        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk"));

        // Resolver dismisses at the end of resolutionTimeout (t0 + 60): 60 seconds were paused.
        _warp(t0 + RESOLUTION);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        uint64 shiftedDeadline = t0 + CHALLENGE + RESOLUTION;
        assertEq(_proposal(pid).challengeDeadline, shiftedDeadline);

        // Finalize is blocked; honest stakeholders still have the full 60s challenge window.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, shiftedDeadline));
        engine.finalize(pid);

        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }

    /// P3-02b: chained junk challenges from multiple colluding keys accumulate paused duration so
    /// honest stakeholders still receive the full `challengePeriod` of Pending time.
    function test_P3_02b_chainedAlliedChallengesCannotLockOutHonestStakeholders() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, HEALTHY);
        uint64 t0 = _now();
        bytes32 pid = engine.proposeTransition(subject, OFFLINE);

        // Round 1: signerA challenges at t0; resolver dismisses after 30s.
        vm.prank(signerA);
        engine.challenge(pid, keccak256("junk-1"));
        _warp(t0 + 30);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(_proposal(pid).challengeDeadline, t0 + CHALLENGE + 30);

        // Round 2: signerB immediately re-challenges at t0 + 30; resolver dismisses after 30s.
        vm.prank(signerB);
        engine.challenge(pid, keccak256("junk-2"));
        _warp(t0 + 60);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        uint64 shiftedDeadline = t0 + CHALLENGE + 60;
        assertEq(_proposal(pid).challengeDeadline, shiftedDeadline);

        // Finalize is blocked; honest creator can still challenge and have it upheld.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, shiftedDeadline));
        engine.finalize(pid);

        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }

    // ----------------------------------------------------------------- P3-03

    /// P3-03: `registerPolicy` now enforces `resolutionTimeout >= 60` (same 60 s floor as
    /// `challengePeriod`), rejecting 1-second and 59-second resolver timeouts.
    function test_P3_03_shortResolutionTimeoutRejected() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.resolutionTimeout = 1;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("P3-03-ONE-SEC-RES"), c);

        c.resolutionTimeout = 59;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("P3-03-59-SEC-RES"), c);

        c.resolutionTimeout = 60;
        registry.registerPolicy(keccak256("P3-03-60-SEC-RES"), c);
        assertEq(registry.getPolicy(keccak256("P3-03-60-SEC-RES")).resolutionTimeout, 60);
    }

    // ----------------------------------------------------------------- P3-04

    /// P3-04: idempotent `submitEvidence` now checks `_records[evidenceId].exists` before the
    /// observation-window and policy-TTL checks (after verifying the signature and active source
    /// authorization), so retrying a landed item returns its id across `validUntil` and after a
    /// TTL-shortening migration while unsigned or unauthorized callers still revert.
    function test_P3_04_idempotentRelaySucceedsAcrossBoundaryAndMigration() public {
        (bytes32 h, uint64 o, uint64 u, bytes memory sig) = _presign(keyA, subject, SOURCE_A, OFFLINE, 90, 42);
        bytes32 id = evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig);
        assertTrue(evidence.getEvidence(id).exists);

        // Case 1: policy migrates to a shorter TTL (60s < span 90s); replaying the already-landed
        // item returns `id` with no events.
        uint256 snap = vm.snapshotState();
        IArkRegistry.PolicyConfig memory v2 = _config(2, 2, 6_000);
        v2.previousPolicyId = POLICY;
        v2.evidenceTTL = 60;
        bytes32 v2Id = keccak256("P3-04-SHORT-TTL");
        registry.registerPolicy(v2Id, v2);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2Id);
        vm.recordLogs();
        assertEq(evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig), id);
        assertEq(vm.getRecordedLogs().length, 0);
        vm.revertToState(snap);

        // Case 2: 1 second after `validUntil`; replaying the already-landed item returns `id` with
        // no events.
        _warp(u + 1);
        vm.recordLogs();
        assertEq(evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, sig), id);
        assertEq(vm.getRecordedLogs().length, 0);

        // Case 3: an unauthorized signer or empty signature cannot probe or short-circuit.
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.InvalidSignatureLength.selector, 0));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, "");
        bytes memory wrongSig = _signEvidence(keyD, subject, SOURCE_A, h, OFFLINE, o, u, 42);
        vm.expectRevert(abi.encodeWithSelector(IArkEvidence.UnauthorizedSource.selector, SOURCE_A, signerD));
        evidence.submitEvidence(subject, SOURCE_A, h, OFFLINE, o, u, 42, wrongSig);
    }
}
