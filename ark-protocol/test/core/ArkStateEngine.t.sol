// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkStateEngineTest is ArkTestBase {
    // ------------------------------------------------------------- lifecycle

    function test_lifecycle_proposeAndFinalize() public {
        bytes32 a = _submit(keyA, SOURCE_A, OFFLINE);
        bytes32 b = _submit(keyB, SOURCE_B, OFFLINE);
        uint64 t = _now();
        bytes32[] memory ids = _ids(a, b);
        bytes32 root = keccak256(abi.encode(ids));
        bytes32 expectedId =
            keccak256(abi.encode(block.chainid, address(engine), subject, POLICY, uint64(0), UNKNOWN, OFFLINE, root));

        vm.expectEmit(address(engine));
        emit IArkStateEngine.StateInitialized(subject, UNKNOWN);
        vm.expectEmit(address(engine));
        emit IArkStateEngine.TransitionProposed(
            expectedId,
            subject,
            stranger,
            POLICY,
            0,
            UNKNOWN,
            OFFLINE,
            root,
            ids,
            2,
            2,
            t + CHALLENGE,
            t + CHALLENGE + TTL
        );
        vm.prank(stranger);
        bytes32 id = engine.proposeTransition(subject, OFFLINE);
        assertEq(id, expectedId);

        IArkStateEngine.Proposal memory p = _proposal(id);
        assertEq(p.subjectId, subject);
        assertEq(p.policyId, POLICY);
        assertEq(p.fromState, UNKNOWN);
        assertEq(p.toState, OFFLINE);
        assertEq(p.evidenceRoot, root);
        assertEq(p.subjectVersion, 0);
        assertEq(p.proposedAt, t);
        assertEq(p.challengeDeadline, t + CHALLENGE);
        assertEq(p.expiresAt, t + CHALLENGE + TTL);
        assertEq(p.proposer, stranger);
        assertEq(p.challengedAt, 0);
        assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Pending));
        assertEq(p.participants, 2);
        assertEq(p.agreeing, 2);

        _warp(t + CHALLENGE);
        vm.expectEmit(address(engine));
        emit IArkStateEngine.StateTransitioned(subject, id, stranger, UNKNOWN, OFFLINE, 1);
        vm.prank(stranger);
        engine.finalize(id);

        IArkStateEngine.StateRecord memory s = engine.getState(subject);
        assertEq(s.currentState, OFFLINE);
        assertEq(s.version, 1);
        assertEq(s.lastTransitionAt, t + CHALLENGE);
        assertEq(s.lastTransitionId, id);
        assertTrue(s.initialized);
        assertEq(uint8(_status(id)), uint8(IArkStateEngine.ProposalStatus.Finalized));

        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, id, IArkStateEngine.ProposalStatus.Finalized
            )
        );
        engine.finalize(id);
    }

    function test_getState_beforeInitialization() public {
        IArkStateEngine.StateRecord memory s = engine.getState(subject);
        assertEq(s.currentState, UNKNOWN);
        assertEq(s.version, 0);
        assertFalse(s.initialized);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.StateInitialized(subject, UNKNOWN);
        engine.initializeSubject(subject);
        assertTrue(engine.getState(subject).initialized);

        vm.recordLogs();
        engine.initializeSubject(subject); // idempotent, no event
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_unknownSubject_zeroIdRevertsWithSubjectNotFound() public {
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotFound.selector, bytes32(0)));
        engine.getState(bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotFound.selector, bytes32(0)));
        engine.proposeTransition(bytes32(0), OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotFound.selector, bytes32(0)));
        engine.initializeSubject(bytes32(0));
    }

    function test_constructor_validatesModules() public {
        vm.expectRevert(IArkStateEngine.InvalidModule.selector);
        new ArkStateEngine(address(0), address(evidence));
        vm.expectRevert(IArkStateEngine.InvalidModule.selector);
        new ArkStateEngine(address(registry), address(0));
        ArkEvidence foreign = new ArkEvidence(address(new ArkRegistry(owner)));
        vm.expectRevert(IArkStateEngine.InvalidModule.selector);
        new ArkStateEngine(address(registry), address(foreign));
    }

    function test_invalidTargetState() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InvalidTargetState.selector, UNKNOWN));
        engine.proposeTransition(subject, UNKNOWN); // equals current state
        bytes32 bogus = keccak256("DEGRADED");
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InvalidTargetState.selector, bogus));
        engine.proposeTransition(subject, bogus);
    }

    function test_insufficientEvidence() public {
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, OFFLINE);
        _submit(keyA, SOURCE_A, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);
    }

    // ------------------------------------------------------ aggregation rule

    /// API health: 3 monitors, 2 OFFLINE + 1 HEALTHY. Policy: minParticipants 2, minAgreeing 2,
    /// minAgreementBps 6000. OFFLINE passes (2/3 = 6666 bps, 2 agreeing); HEALTHY fails (1 agreeing).
    function test_mixedOutcomes_apiHealth() public {
        bytes32 a = _submit(keyA, SOURCE_A, OFFLINE);
        bytes32 b = _submit(keyB, SOURCE_B, OFFLINE);
        bytes32 c = _submit(keyC, SOURCE_C, HEALTHY);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 1, 2));
        engine.proposeTransition(subject, HEALTHY);

        bytes32 id = engine.proposeTransition(subject, OFFLINE);
        IArkStateEngine.Proposal memory p = _proposal(id);
        assertEq(p.participants, 3);
        assertEq(p.agreeing, 2);
        // The dissenting HEALTHY evidence is part of the committed evidence set.
        assertEq(p.evidenceRoot, keccak256(abi.encode(_ids(a, b, c))));
    }

    /// 2 of 3 agreeing is 6666 bps: a 6666 policy passes, a 6667 policy fails.
    function test_mixedOutcomes_bpsBoundary() public {
        bytes32 pass = _subjectWithPolicy(keccak256("P6666"), _config(2, 2, 6_666), keccak256("s-6666"));
        _submitFor(pass, keyA, SOURCE_A, OFFLINE);
        _submitFor(pass, keyB, SOURCE_B, OFFLINE);
        _submitFor(pass, keyC, SOURCE_C, HEALTHY);
        engine.proposeTransition(pass, OFFLINE);

        bytes32 fail = _subjectWithPolicy(keccak256("P6667"), _config(2, 2, 6_667), keccak256("s-6667"));
        _submitFor(fail, keyA, SOURCE_A, OFFLINE);
        _submitFor(fail, keyB, SOURCE_B, OFFLINE);
        _submitFor(fail, keyC, SOURCE_C, HEALTHY);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 3, 6_667));
        engine.proposeTransition(fail, OFFLINE);
    }

    /// The proposer cannot omit dissent: every active source's fresh evidence is counted.
    function test_cherryPicking_dissentCannotBeOmitted() public {
        bytes32 strict = _subjectWithPolicy(keccak256("P7000"), _config(2, 2, 7_000), keccak256("s-7000"));
        _submitFor(strict, keyA, SOURCE_A, OFFLINE);
        _submitFor(strict, keyB, SOURCE_B, OFFLINE);
        // Without C's dissent this would be 2/2 = 100%.
        _submitFor(strict, keyC, SOURCE_C, HEALTHY);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 3, 7_000));
        engine.proposeTransition(strict, OFFLINE);
    }

    /// A source's newer observation replaces its older one; a source counts at most once.
    function test_onlyLatestEvidencePerSourceCounts() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _skip(1);
        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);
    }

    // ----------------------------------------------------- evidence freshness

    /// Evidence observed before the last finalized transition cannot drive the next proposal,
    /// even while it is still within its validity window.
    function test_staleEvidence_beforeLastTransitionIgnored() public {
        _submit(keyA, SOURCE_A, OFFLINE); // dissent for the HEALTHY transition below
        _submit(keyB, SOURCE_B, HEALTHY);
        _submit(keyC, SOURCE_C, HEALTHY);
        bytes32 id = engine.proposeTransition(subject, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(id);
        uint64 finalizedAt = _now();

        // C flips to OFFLINE. A's OFFLINE evidence is still valid but predates the transition.
        _skip(1);
        _submit(keyC, SOURCE_C, OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);

        // Fresh evidence from A makes the transition possible.
        _skip(1);
        _submit(keyA, SOURCE_A, OFFLINE);
        bytes32 next = engine.proposeTransition(subject, OFFLINE);
        assertEq(_proposal(next).participants, 2);
        assertGt(_now(), finalizedAt);
    }

    /// Boundary: evidence observed exactly at `lastTransitionAt` is excluded; one second later counts.
    function test_staleEvidence_sameTimestampBoundary() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        _skip(CHALLENGE);
        engine.finalize(id);
        assertEq(engine.getState(subject).lastTransitionAt, _now());

        _submit(keyA, SOURCE_A, HEALTHY); // observedAt == lastTransitionAt
        _submit(keyB, SOURCE_B, HEALTHY);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, HEALTHY);

        _skip(1);
        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, HEALTHY);
        engine.proposeTransition(subject, HEALTHY);
    }

    function test_expiredEvidenceNotCounted() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        uint64 validUntil = _now() + VALIDITY;

        _warp(validUntil); // still valid at validUntil
        bytes32 id = engine.proposeTransition(subject, OFFLINE);
        assertEq(_proposal(id).participants, 2);

        _warp(validUntil + 1);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, HEALTHY);
    }

    function test_deactivatedSource_evidenceNotCounted() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);

        vm.prank(creator);
        registry.configureSource(subject, SOURCE_B, signerB, false);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);

        // Reactivation does not revive evidence observed before it.
        _skip(1);
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_B, signerB, true);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);

        _skip(1);
        _submit(keyB, SOURCE_B, OFFLINE);
        engine.proposeTransition(subject, OFFLINE);
    }

    function test_rotatedSigner_evidenceNotCounted() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_B, signerD, true);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 1, 2));
        engine.proposeTransition(subject, OFFLINE);

        _skip(1);
        _submit(keyD, SOURCE_B, OFFLINE);
        engine.proposeTransition(subject, OFFLINE);
    }

    // -------------------------------------------------------- policy changes

    function _registerV2(uint32 ttl) private returns (bytes32 v2) {
        v2 = keccak256("POLICY_V2");
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.previousPolicyId = POLICY;
        c.evidenceTTL = ttl;
        registry.registerPolicy(v2, c);
    }

    /// Evidence accepted under the old policy's TTL is re-checked against the current policy.
    function test_migration_rechecksEvidenceTTL() public {
        _submit(keyA, SOURCE_A, OFFLINE); // span 90
        _submit(keyB, SOURCE_B, OFFLINE);
        bytes32 v2 = _registerV2(60);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, 0, 2));
        engine.proposeTransition(subject, OFFLINE);
    }

    /// A migration supersedes proposals created under the previous policy.
    function test_migration_supersedesPendingProposal() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        bytes32 v2 = _registerV2(TTL);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2);

        _skip(CHALLENGE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.StaleProposal.selector, id));
        engine.finalize(id);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(id, subject, IArkStateEngine.ExpiryReason.Superseded);
        engine.expireProposal(id);

        // The same evidence can back a new proposal under the new policy.
        bytes32 again = engine.proposeTransition(subject, OFFLINE);
        assertEq(_proposal(again).policyId, v2);
    }

    // ------------------------------------------------- concurrent proposals

    function test_duplicateProposalRejected() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalAlreadyExists.selector, id));
        engine.proposeTransition(subject, OFFLINE);
    }

    function test_concurrentProposals_staleNeverFinalizes() public {
        bytes32 p1 = _proposeWithTwo(OFFLINE);
        _skip(1);
        _submit(keyC, SOURCE_C, OFFLINE); // different evidence set -> different proposal
        bytes32 p2 = engine.proposeTransition(subject, OFFLINE);
        assertTrue(p1 != p2);

        _warp(_proposal(p2).challengeDeadline);
        engine.finalize(p1);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.StaleProposal.selector, p2));
        engine.finalize(p2);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(p2, subject, IArkStateEngine.ExpiryReason.Superseded);
        engine.expireProposal(p2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, p2, IArkStateEngine.ProposalStatus.Expired
            )
        );
        engine.finalize(p2);
        assertEq(engine.getState(subject).version, 1);
    }

    /// Opinion flips while a proposal is pending: the newer, opposite proposal finalizing first
    /// makes the older one stale.
    function test_concurrentProposals_oppositeTargets() public {
        bytes32 offline = _proposeWithTwo(OFFLINE);
        _skip(1);
        _submit(keyA, SOURCE_A, HEALTHY);
        _submit(keyB, SOURCE_B, HEALTHY);
        _submit(keyC, SOURCE_C, HEALTHY);
        bytes32 healthy = engine.proposeTransition(subject, HEALTHY);

        _warp(_proposal(healthy).challengeDeadline);
        engine.finalize(healthy);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.StaleProposal.selector, offline));
        engine.finalize(offline);
        assertEq(engine.getState(subject).currentState, HEALTHY);
    }

    // ------------------------------------------------- finalize boundaries

    function test_finalize_deadlineBoundaries() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        uint64 deadline = _proposal(id).challengeDeadline;

        _warp(deadline - 1);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ChallengeWindowActive.selector, deadline));
        engine.finalize(id);

        _warp(deadline);
        engine.finalize(id);
    }

    function test_finalize_afterDeadlinePlusOne() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        _warp(_proposal(id).challengeDeadline + 1);
        engine.finalize(id);
        assertEq(engine.getState(subject).currentState, OFFLINE);
    }

    function test_finalize_expiryBoundaries() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        uint64 expiresAt = _proposal(id).expiresAt;

        _warp(expiresAt);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.ProposalNotExpirable.selector, id));
        engine.expireProposal(id);
        uint256 snap = vm.snapshotState();
        engine.finalize(id); // last finalizable second
        vm.revertToState(snap);

        _warp(expiresAt + 1);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.FinalizationWindowElapsed.selector, expiresAt));
        engine.finalize(id);

        vm.expectEmit(address(engine));
        emit IArkStateEngine.ProposalExpired(id, subject, IArkStateEngine.ExpiryReason.FinalizationWindowElapsed);
        engine.expireProposal(id);
        assertEq(uint8(_status(id)), uint8(IArkStateEngine.ProposalStatus.Expired));
    }

    function test_expire_invalidStatus() public {
        bytes32 missing = keccak256("missing");
        vm.expectRevert(
            abi.encodeWithSelector(
                IArkStateEngine.InvalidProposalStatus.selector, missing, IArkStateEngine.ProposalStatus.None
            )
        );
        engine.expireProposal(missing);
    }

    /// Worst case: MAX_SOURCES_PER_SUBJECT (16) sources, all with fresh evidence.
    function test_proposeTransition_maxSourcesGas() public {
        _submit(keyA, SOURCE_A, OFFLINE);
        _submit(keyB, SOURCE_B, OFFLINE);
        _submit(keyC, SOURCE_C, OFFLINE);
        for (uint256 i = 3; i < 16; ++i) {
            uint256 key = 0x1000 + i;
            bytes32 sourceId = bytes32(i);
            vm.prank(creator);
            registry.configureSource(subject, sourceId, vm.addr(key), true);
        }
        _skip(1);
        for (uint256 i = 3; i < 16; ++i) {
            _submit(0x1000 + i, bytes32(i), OFFLINE);
        }
        uint256 before = gasleft();
        bytes32 id = engine.proposeTransition(subject, OFFLINE);
        uint256 used = before - gasleft();
        emit log_named_uint("proposeTransition gas (16 sources)", used);
        assertEq(_proposal(id).participants, 16);
        assertLt(used, 1_000_000);
    }

    function test_inactiveSubject_blocksProposeAndFinalize() public {
        bytes32 id = _proposeWithTwo(OFFLINE);
        vm.prank(creator);
        registry.setSubjectActive(subject, false);

        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotActive.selector, subject));
        engine.proposeTransition(subject, HEALTHY);

        _skip(CHALLENGE);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.SubjectNotActive.selector, subject));
        engine.finalize(id);

        vm.prank(creator);
        registry.setSubjectActive(subject, true);
        engine.finalize(id);
    }
}
