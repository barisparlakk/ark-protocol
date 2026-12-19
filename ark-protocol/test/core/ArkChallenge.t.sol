// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkChallengeTest is ArkTestBase {
    bytes32 internal constant REASON = keccak256("counter-evidence");
    bytes32 internal pid;

    function setUp() public override {
        super.setUp();
        pid = _proposeWithTwo(OFFLINE);
    }

    function _statusError(IArkStateEngine.ProposalStatus status) private view returns (bytes memory) {
        return abi.encodeWithSelector(IArkStateEngine.InvalidProposalStatus.selector, pid, status);
    }

    // ------------------------------------------------------------- challenge

    function test_challenge_windowBoundaries() public {
        uint64 deadline = _proposal(pid).challengeDeadline;

        uint256 snap = vm.snapshotState();
        _warp(deadline - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON); // last challengeable second
        vm.revertToState(snap);

        _warp(deadline);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, deadline));
        engine.challenge(pid, REASON);

        _warp(deadline + 1);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, deadline));
        engine.challenge(pid, REASON);
    }

    function test_challenge_emitsAndBlocksFinalize() public {
        uint64 t = _now();
        vm.expectEmit(address(engine));
        emit IArkStateEngine.TransitionChallenged(pid, subject, signerC, REASON, t + RESOLUTION);
        vm.prank(signerC); // active source signer
        engine.challenge(pid, REASON);

        IArkStateEngine.Proposal memory p = _proposal(pid);
        assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Challenged));
        assertEq(p.challengedAt, t);

        _warp(p.challengeDeadline);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Challenged));
        engine.finalize(pid);
    }

    function test_challenge_authorizedChallengers() public {
        address[2] memory allowed = [creator, signerA];
        for (uint256 i; i < allowed.length; ++i) {
            uint256 snap = vm.snapshotState();
            vm.prank(allowed[i]);
            engine.challenge(pid, REASON);
            vm.revertToState(snap);
        }

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, stranger));
        engine.challenge(pid, REASON);

        // The resolver judges challenges, so it may not raise one.
        vm.prank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, resolver));
        engine.challenge(pid, REASON);

        // A deactivated source signer loses the right to challenge.
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_C, signerC, false);
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, signerC));
        engine.challenge(pid, REASON);
    }

    function test_challenge_zeroReasonRejected() public {
        vm.prank(creator);
        vm.expectRevert(IArkStateEngine.InvalidReasonHash.selector);
        engine.challenge(pid, bytes32(0));
    }

    function test_challenge_unknownProposal() public {
        bytes32 missing = keccak256("missing");
        vm.prank(creator);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, missing, IArkStateEngine.ProposalStatus.None
            )
        );
        engine.challenge(missing, REASON);
    }

    /// Each stakeholder may challenge once; others may still challenge after a dismissal while the
    /// paused-clock deadline (`proposedAt + challengePeriod + pausedDuration`) has not passed.
    function test_challenge_oncePerStakeholder() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(signerA);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Challenged));
        engine.challenge(pid, REASON);

        vm.prank(resolver);
        engine.dismissChallenge(pid);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid));
        engine.challenge(pid, REASON);

        _skip(1);
        uint64 t = _now();
        vm.expectEmit(address(engine));
        emit IArkStateEngine.TransitionChallenged(pid, subject, signerC, REASON, t + RESOLUTION);
        vm.prank(signerC);
        engine.challenge(pid, REASON);
        assertEq(_proposal(pid).challengedAt, t); // latest challenge
    }

    /// A stakeholder that is also the policy resolver may not challenge: accuser and judge differ.
    function test_challenge_resolverWhoIsAlsoStakeholderRejected() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.resolver = signerC;
        bytes32 s2 = _subjectWithPolicy(keccak256("RESOLVER-IS-SOURCE"), c, keccak256("s2"));
        _submitFor(s2, keyA, SOURCE_A, OFFLINE);
        _submitFor(s2, keyB, SOURCE_B, OFFLINE);
        bytes32 p2 = engine.proposeTransition(s2, OFFLINE);
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, signerC));
        engine.challenge(p2, REASON);
    }

    /// Pausing the challenge clock preserves the remaining window across dismissal; challenges
    /// close once the effective deadline (`proposedAt + challengePeriod + pausedDuration`) arrives.
    function test_challenge_closedAfterOriginalDeadline() public {
        uint64 original = _proposal(pid).challengeDeadline;
        _warp(original - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(original + 10);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        // 1 second remained before the challenge and 11 seconds were paused -> deadline shifts to original + 11.
        uint64 effective = original + 11;
        assertEq(_proposal(pid).challengeDeadline, effective);

        // One second remains at dismissal, so another stakeholder can still challenge.
        uint256 snap = vm.snapshotState();
        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.revertToState(snap);

        _warp(effective);
        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, effective));
        engine.challenge(pid, REASON);
    }

    // --------------------------------------------------------------- resolve

    function test_resolve_challengeUpheldRejects() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        IArkStateEngine.Proposal memory before = _proposal(pid);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(pid, subject, resolver, true, before.challengeDeadline, before.expiresAt);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));

        _warp(before.challengeDeadline);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Rejected));
        engine.finalize(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Rejected));
        engine.expireProposal(pid);
        // A rejected evidence set cannot be re-proposed.
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalAlreadyExists.selector, pid));
        engine.proposeTransition(subject, OFFLINE);
    }

    /// An early dismissal pauses the challenge clock during `Challenged`, shifting `challengeDeadline`
    /// and `expiresAt` forward by the paused duration so no stakeholder loses Pending time.
    function test_resolve_dismissalKeepsOriginalWindow() public {
        IArkStateEngine.Proposal memory before = _proposal(pid);
        _skip(5);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _skip(5);

        uint64 expectedDeadline = before.challengeDeadline + 5;
        uint64 expectedExpires = before.expiresAt + 5;
        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(pid, subject, resolver, false, expectedDeadline, expectedExpires);
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        IArkStateEngine.Proposal memory p = _proposal(pid);
        assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Pending));
        assertEq(p.challengeDeadline, expectedDeadline);
        assertEq(p.expiresAt, expectedExpires);

        _warp(before.challengeDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, expectedDeadline));
        engine.finalize(pid);
        _warp(expectedDeadline);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// A dismissal after the original deadline shifts `challengeDeadline` by the full paused
    /// duration (keeping any remaining Pending seconds) and moves `expiresAt` with it.
    function test_resolve_lateDismissalFinalizableFromDismissal() public {
        uint64 original = _proposal(pid).challengeDeadline;
        _warp(original - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(original + 20);
        uint64 t = _now();
        // 21 seconds paused (from original - 1 to original + 20) -> 1 second of Pending remains.
        uint64 expectedDeadline = t + 1;

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(pid, subject, resolver, false, expectedDeadline, expectedDeadline + TTL);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(_proposal(pid).challengeDeadline, expectedDeadline);
        assertEq(_proposal(pid).expiresAt, expectedDeadline + TTL);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, expectedDeadline));
        engine.finalize(pid);
        _warp(expectedDeadline);
        engine.finalize(pid); // evidence observed at proposedAt is still valid (VALIDITY 90)
    }

    function test_resolve_misuse() public {
        // Resolve an unchallenged proposal.
        vm.startPrank(resolver);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.upholdChallenge(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.dismissChallenge(pid);
        vm.stopPrank();

        vm.prank(creator);
        engine.challenge(pid, REASON);

        // Non-resolver (including the subject creator and registry owner).
        address[3] memory notResolver = [stranger, creator, owner];
        for (uint256 i; i < notResolver.length; ++i) {
            vm.startPrank(notResolver[i]);
            vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedResolver.selector, notResolver[i]));
            engine.upholdChallenge(pid);
            vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedResolver.selector, notResolver[i]));
            engine.dismissChallenge(pid);
            vm.stopPrank();
        }

        // Double resolve.
        vm.startPrank(resolver);
        engine.upholdChallenge(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Rejected));
        engine.dismissChallenge(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Rejected));
        engine.upholdChallenge(pid);
        vm.stopPrank();
    }

    function test_resolve_doubleDismissRejected() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.startPrank(resolver);
        engine.dismissChallenge(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.upholdChallenge(pid);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.dismissChallenge(pid);
        vm.stopPrank();
    }

    /// Worst case for a fixed stakeholder set of K eligible challengers (here K = 4: creator + 3
    /// sources): every stakeholder challenges and the resolver uses its full `resolutionTimeout`
    /// each time. Finalization is still possible at `proposedAt + challengePeriod + K * resolutionTimeout`.
    function test_resolve_worstCaseDelayBounded() public {
        IArkStateEngine.Proposal memory p = _proposal(pid);
        address[4] memory stakeholders = [creator, signerA, signerC, signerB];
        _warp(p.challengeDeadline - 1);
        for (uint256 i; i < stakeholders.length; ++i) {
            vm.prank(stakeholders[i]);
            engine.challenge(pid, REASON);
            _skip(RESOLUTION);
            vm.prank(resolver);
            engine.dismissChallenge(pid);
        }

        uint64 expectedDeadline = p.proposedAt + CHALLENGE + 4 * RESOLUTION;
        assertEq(_proposal(pid).challengeDeadline, expectedDeadline);

        // 1 second of Pending remains after the final dismissal; no eligible stakeholder is left.
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid));
        engine.challenge(pid, REASON);

        _warp(expectedDeadline);
        // Sources re-attest so the finalize-time evidence is still valid.
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// Cumulative paused durations add up accurately across interleaved Pending and Challenged intervals.
    function test_resolve_pausedClockAccumulatesAcrossDismissals() public {
        uint64 t0 = _proposal(pid).proposedAt;
        // 0s Pending elapsed; signerA challenges and pauses for 60s.
        vm.prank(signerA);
        engine.challenge(pid, REASON);
        _skip(60);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(_proposal(pid).challengeDeadline, t0 + CHALLENGE + 60);

        // 20s Pending elapsed; signerB challenges and pauses for 30s.
        _skip(20);
        vm.prank(signerB);
        engine.challenge(pid, REASON);
        _skip(30);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        // Total paused = 90s -> effective deadline = t0 + 60 + 90 = t0 + 150 (40s still left).
        uint64 effective = t0 + CHALLENGE + 90;
        assertEq(_proposal(pid).challengeDeadline, effective);

        // Honest signerC can still challenge on the last second of the 60s Pending budget.
        _warp(effective - 1);
        vm.prank(signerC);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Rejected));
    }

    /// On long-TTL policies, `dismissChallenge` still caps `expiresAt` at `challengeDeadline + 1 hours`.
    function test_resolve_dismissalCapsFinalizeGraceOnLongTTL() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.evidenceTTL = 7 days;
        bytes32 s = _subjectWithPolicy(keccak256("LONG-TTL-DISMISS"), c, keccak256("long-ttl-dismiss"));
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        bytes32 longPid = engine.proposeTransition(s, OFFLINE);
        uint64 initialDeadline = _proposal(longPid).challengeDeadline;
        assertEq(_proposal(longPid).expiresAt, initialDeadline + 1 hours);

        vm.prank(creator);
        engine.challenge(longPid, REASON);
        _skip(25);
        vm.prank(resolver);
        engine.dismissChallenge(longPid);

        assertEq(_proposal(longPid).challengeDeadline, initialDeadline + 25);
        assertEq(_proposal(longPid).expiresAt, initialDeadline + 25 + 1 hours);
    }

    // ------------------------------------------------------- resolver timeout

    function test_resolverTimeout_boundaries() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        uint64 resolveBy = _now() + RESOLUTION;

        _warp(resolveBy);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalNotExpirable.selector, pid));
        engine.expireProposal(pid);
        uint256 snap = vm.snapshotState();
        vm.prank(resolver);
        engine.dismissChallenge(pid); // last second the resolver can act
        vm.revertToState(snap);
        vm.prank(resolver);
        engine.upholdChallenge(pid);
        vm.revertToState(snap);

        _warp(resolveBy + 1);
        vm.startPrank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ResolutionWindowClosed.selector, resolveBy));
        engine.dismissChallenge(pid);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ResolutionWindowClosed.selector, resolveBy));
        engine.upholdChallenge(pid);
        vm.stopPrank();

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(pid, subject, IArkStateEngine.ExpiryReason.ResolverTimeout);
        vm.prank(stranger);
        engine.expireProposal(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Expired));
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }
}
