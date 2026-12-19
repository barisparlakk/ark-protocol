// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 2: PoCs for findings that are open on the ABI v1 candidate (base 4dba7fb).
// Each test PASSES WHILE THE ISSUE IS PRESENT. When a fix lands, the matching test is expected to
// fail; then turn it into a regression test (expect revert) instead of "repairing" it.
// Core hardening round 2 fixed N-01, N-02, N-03, N-06, N-09, H-02b, H-03, M-01, M-02 and M-03;
// their tests now live in ArkPass2Regression.t.sol. What remains here is accepted as is and
// documented (N-04, N-05, N-07, N-08).
// Finding ids (N-xx, and pass-1 ids still open) refer to security/review-pass2.md.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {ArkPass2Base} from "./ArkPass2Base.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkPass2FindingsTest is ArkPass2Base {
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
}
