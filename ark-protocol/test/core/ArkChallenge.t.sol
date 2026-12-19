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

    /// Each stakeholder may challenge once; others may still challenge after a dismissal, as long
    /// as the original deadline has not passed.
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

    /// Challenges stay closed after the original deadline, even if a late dismissal moved
    /// `challengeDeadline` forward.
    function test_challenge_closedAfterOriginalDeadline() public {
        uint64 original = _proposal(pid).challengeDeadline;
        _warp(original - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(original + 10);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(_proposal(pid).challengeDeadline, original + 10);

        vm.prank(signerC);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowClosed.selector, original));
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

    /// An early dismissal does not shorten the window: finalize still waits for the original
    /// deadline, and the finalization window is unchanged.
    function test_resolve_dismissalKeepsOriginalWindow() public {
        IArkStateEngine.Proposal memory before = _proposal(pid);
        _skip(5);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _skip(5);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(
            pid, subject, resolver, false, before.challengeDeadline, before.expiresAt
        );
        vm.prank(resolver);
        engine.dismissChallenge(pid);

        IArkStateEngine.Proposal memory p = _proposal(pid);
        assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Pending));
        assertEq(p.challengeDeadline, before.challengeDeadline);
        assertEq(p.expiresAt, before.expiresAt);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, p.challengeDeadline));
        engine.finalize(pid);
        _warp(p.challengeDeadline);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    /// A dismissal after the original deadline makes the proposal finalizable from the dismissal
    /// time, and moves `expiresAt` with it.
    function test_resolve_lateDismissalFinalizableFromDismissal() public {
        uint64 original = _proposal(pid).challengeDeadline;
        _warp(original - 1);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _warp(original + 20);
        uint64 t = _now();

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(pid, subject, resolver, false, t, t + TTL);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertEq(_proposal(pid).challengeDeadline, t);
        assertEq(_proposal(pid).expiresAt, t + TTL);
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

    /// Worst case: stakeholders challenge one after another right before the original deadline and
    /// the resolver uses its full timeout each time. Finalization is still possible by
    /// proposedAt + challengePeriod + resolutionTimeout.
    function test_resolve_worstCaseDelayBounded() public {
        IArkStateEngine.Proposal memory p = _proposal(pid);
        uint64 original = p.challengeDeadline;
        address[3] memory stakeholders = [creator, signerA, signerC];
        _warp(original - 1);
        for (uint256 i; i < stakeholders.length; ++i) {
            vm.prank(stakeholders[i]);
            engine.challenge(pid, REASON);
            vm.prank(resolver);
            engine.dismissChallenge(pid); // dismissed in the same second
        }
        // The last stakeholder (signerB) waits for the latest possible moment and the resolver
        // takes its full timeout.
        vm.prank(signerB);
        engine.challenge(pid, REASON);
        _warp(original - 1 + RESOLUTION);
        vm.prank(resolver);
        engine.dismissChallenge(pid);
        assertLe(_proposal(pid).challengeDeadline, p.proposedAt + CHALLENGE + RESOLUTION);

        // Sources re-attest so the finalize-time evidence is still valid.
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        engine.finalize(pid);
        assertEq(engine.getState(subject).currentState, OFFLINE);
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
