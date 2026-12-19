// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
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
        address[3] memory allowed = [creator, resolver, signerA];
        for (uint256 i; i < allowed.length; ++i) {
            uint256 snap = vm.snapshotState();
            vm.prank(allowed[i]);
            engine.challenge(pid, REASON);
            vm.revertToState(snap);
        }

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedChallenger.selector, stranger));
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

    function test_challenge_onlyOncePerProposal() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(signerA);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Challenged));
        engine.challenge(pid, REASON);

        vm.prank(resolver);
        engine.resolveChallenge(pid, false);
        vm.prank(signerA);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.AlreadyChallenged.selector, pid));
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
        engine.resolveChallenge(pid, true);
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

    function test_resolve_challengeDismissedFinalizesImmediately() public {
        _skip(5);
        vm.prank(creator);
        engine.challenge(pid, REASON);
        _skip(5);
        uint64 t = _now();

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ChallengeResolved(pid, subject, resolver, false, t, t + TTL);
        vm.prank(resolver);
        engine.resolveChallenge(pid, false);

        IArkStateEngine.Proposal memory p = _proposal(pid);
        assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Pending));
        assertEq(p.challengeDeadline, t);
        assertEq(p.expiresAt, t + TTL);

        engine.finalize(pid); // before the original deadline
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    function test_resolve_misuse() public {
        // Resolve an unchallenged proposal.
        vm.prank(resolver);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.resolveChallenge(pid, true);

        vm.prank(creator);
        engine.challenge(pid, REASON);

        // Non-resolver (including the subject creator and registry owner).
        address[3] memory notResolver = [stranger, creator, owner];
        for (uint256 i; i < notResolver.length; ++i) {
            vm.prank(notResolver[i]);
            vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.UnauthorizedResolver.selector, notResolver[i]));
            engine.resolveChallenge(pid, true);
        }

        // Double resolve.
        vm.prank(resolver);
        engine.resolveChallenge(pid, true);
        vm.prank(resolver);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Rejected));
        engine.resolveChallenge(pid, false);
    }

    function test_resolve_doubleDismissRejected() public {
        vm.prank(creator);
        engine.challenge(pid, REASON);
        vm.prank(resolver);
        engine.resolveChallenge(pid, false);
        vm.prank(resolver);
        vm.expectRevert(_statusError(IArkStateEngine.ProposalStatus.Pending));
        engine.resolveChallenge(pid, true);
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
        engine.resolveChallenge(pid, false); // last second the resolver can act
        vm.revertToState(snap);

        _warp(resolveBy + 1);
        vm.prank(resolver);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ResolutionWindowClosed.selector, resolveBy));
        engine.resolveChallenge(pid, false);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(pid, subject, IArkStateEngine.ExpiryReason.ResolverTimeout);
        vm.prank(stranger);
        engine.expireProposal(pid);
        assertEq(uint8(_status(pid)), uint8(IArkStateEngine.ProposalStatus.Expired));
        assertEq(engine.getState(subject).currentState, UNKNOWN);
    }
}
