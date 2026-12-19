// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";
import {ArkProtocolHandler} from "./handlers/ArkProtocolHandler.sol";

/// @notice Main stateful invariant campaign (`fail_on_revert = false`) over ARK Protocol.
contract ArkProtocolInvariantTest is StdInvariant, Test {
    ArkRegistry internal registry;
    ArkEvidence internal evidence;
    ArkStateEngine internal engine;
    ArkProtocolHandler internal handler;

    address internal creator = makeAddr("inv-creator");
    address internal resolver = makeAddr("inv-resolver");
    address internal outsider = makeAddr("inv-outsider");

    bytes32 internal constant SCHEMA_ID = keccak256("INV_SCHEMA_V1");
    bytes32 internal constant POLICY_1 = keccak256("INV_POLICY_1");
    bytes32 internal constant POLICY_2 = keccak256("INV_POLICY_2");

    bytes32 internal constant STATE_UNKNOWN = keccak256("UNKNOWN");
    bytes32 internal constant STATE_HEALTHY = keccak256("HEALTHY");
    bytes32 internal constant STATE_OFFLINE = keccak256("OFFLINE");
    bytes32 internal constant STATE_DEGRADED = keccak256("DEGRADED");

    bytes32[2] internal subjects;
    bytes32[4] internal states;
    bytes32[5] internal sourceIds;
    uint256[5] internal sourceKeys;

    function setUp() public {
        vm.warp(1_000);

        registry = new ArkRegistry(address(this));
        evidence = new ArkEvidence(address(registry));
        engine = new ArkStateEngine(address(registry), address(evidence));

        states = [STATE_UNKNOWN, STATE_HEALTHY, STATE_OFFLINE, STATE_DEGRADED];
        bytes32[] memory stateList = new bytes32[](4);
        for (uint256 i; i < 4; ++i) {
            stateList[i] = states[i];
        }
        registry.registerSchema(SCHEMA_ID, stateList, STATE_UNKNOWN);

        registry.registerPolicy(
            POLICY_1,
            IArkRegistry.PolicyConfig({
                schemaId: SCHEMA_ID,
                previousPolicyId: bytes32(0),
                minParticipants: 2,
                minAgreeing: 2,
                minAgreementBps: 6_000,
                minParticipationBps: 5_000,
                evidenceTTL: 180,
                challengePeriod: 60,
                resolutionTimeout: 60,
                verifier: address(0),
                resolver: resolver
            })
        );

        registry.registerPolicy(
            POLICY_2,
            IArkRegistry.PolicyConfig({
                schemaId: SCHEMA_ID,
                previousPolicyId: bytes32(0),
                minParticipants: 3,
                minAgreeing: 2,
                minAgreementBps: 6_000,
                minParticipationBps: 6_000,
                evidenceTTL: 240,
                challengePeriod: 60,
                resolutionTimeout: 60,
                verifier: address(0),
                resolver: resolver
            })
        );

        sourceIds = [
            keccak256("inv-src-0"),
            keccak256("inv-src-1"),
            keccak256("inv-src-2"),
            keccak256("inv-src-3"),
            keccak256("inv-src-4")
        ];
        sourceKeys = [uint256(0xA001), 0xA002, 0xA003, 0xA004, 0xA005];

        vm.startPrank(creator);
        subjects[0] = registry.createSubject(keccak256("inv-sub-1"), POLICY_1, keccak256("meta-1"));
        subjects[1] = registry.createSubject(keccak256("inv-sub-2"), POLICY_2, keccak256("meta-2"));
        for (uint256 i; i < 4; ++i) {
            registry.configureSource(subjects[0], sourceIds[i], vm.addr(sourceKeys[i]), true);
        }
        for (uint256 j; j < 5; ++j) {
            registry.configureSource(subjects[1], sourceIds[j], vm.addr(sourceKeys[j]), true);
        }
        vm.stopPrank();

        vm.warp(1_010);

        handler = new ArkProtocolHandler(
            registry,
            evidence,
            engine,
            creator,
            resolver,
            outsider,
            SCHEMA_ID,
            states,
            subjects,
            sourceIds,
            sourceKeys
        );

        targetContract(address(handler));
    }

    /// @notice `version` per subject never decreases and increases by exactly 1 per StateTransitioned.
    function invariant_versionMonotonicAndMatchesTransitions() public view {
        assertFalse(handler.ghostVersionDecreased(), "subject version decreased");
        assertFalse(handler.ghostVersionJumpInvalid(), "subject version did not increment by 1 on finalize");
        for (uint256 i; i < 2; ++i) {
            bytes32 sub = subjects[i];
            IArkStateEngine.StateRecord memory st = engine.getState(sub);
            assertEq(st.version, handler.ghostTransitionCount(sub), "version != StateTransitioned count");
            assertEq(st.version, handler.ghostExpectedVersion(sub), "version != ghost expected version");
        }
    }

    /// @notice `currentState` changes only via `finalize` and is always a valid schema state.
    function invariant_stateChangesOnlyViaFinalizeAndValidSchemaState() public view {
        assertFalse(handler.ghostStateChangedOutsideFinalize(), "state or version mutated outside finalize");
        for (uint256 i; i < 2; ++i) {
            bytes32 sub = subjects[i];
            IArkStateEngine.StateRecord memory st = engine.getState(sub);
            assertEq(st.currentState, handler.ghostExpectedState(sub), "currentState diverged from finalize-only model");
            assertTrue(registry.isValidState(SCHEMA_ID, st.currentState), "currentState is not in subject schema");
        }
    }

    /// @notice No proposal ever finalizes before `challengeDeadline`, while `Challenged` (or any
    ///         non-Pending status), or after `expiresAt`.
    function invariant_finalizeWindowAndStatusBounds() public view {
        assertFalse(handler.ghostFinalizedBeforeDeadline(), "finalized before challengeDeadline");
        assertFalse(handler.ghostFinalizedWhileChallenged(), "finalized while Challenged");
        assertFalse(handler.ghostFinalizedFromNonPending(), "finalized from non-Pending status");
        assertFalse(handler.ghostFinalizedAfterExpiry(), "finalized after expiresAt");
    }

    /// @notice At every successful finalize, the finalize-time evidence set satisfied all four
    ///         policy thresholds and matched the emitted evidence root and counts.
    function invariant_finalizeEvidenceMetPolicyThresholds() public view {
        assertFalse(handler.ghostFinalizedWithoutThresholds(), "finalize succeeded without meeting policy thresholds");
    }

    /// @notice The policy resolver never succeeds in challenging, unauthorized actors never
    ///         challenge, and each stakeholder challenges any proposal at most once.
    function invariant_resolverNeverChallengesAndStakeholderAtMostOnce() public view {
        assertFalse(handler.ghostResolverChallenged(), "policy resolver succeeded in challenging");
        assertFalse(handler.ghostUnauthorizedChallenged(), "non-stakeholder succeeded in challenging");
        assertFalse(handler.ghostDuplicateChallenger(), "stakeholder challenged same proposal twice");

        uint256 n = handler.proposalCount();
        for (uint256 i; i < n; ++i) {
            bytes32 pid = handler.proposalIds(i);
            assertEq(handler.ghostChallengerCount(pid, resolver), 0, "resolver challenge count > 0");
            assertEq(handler.ghostChallengerCount(pid, outsider), 0, "outsider challenge count > 0");
            assertLe(handler.ghostChallengerCount(pid, creator), 1, "creator challenged > 1");
            for (uint256 k; k < 5; ++k) {
                assertLe(handler.ghostChallengerCount(pid, handler.sourceSigners(k)), 1, "signer challenged > 1");
            }
        }
    }

    /// @notice Per (subject, source), the latest evidence `observedAt` is strictly increasing and
    ///         idempotent replay never mutates state or emits a duplicate event.
    function invariant_latestEvidenceObservedAtStrictlyIncreasing() public view {
        assertFalse(handler.ghostObservedAtNotStrictlyIncreasing(), "observedAt failed to strictly increase");
        assertFalse(handler.ghostReplayMutatedState(), "idempotent replay mutated state or emitted log");

        for (uint256 s; s < 2; ++s) {
            bytes32 sub = subjects[s];
            uint256 srcCount = handler.subjectSourceCounts(s);
            for (uint256 k; k < srcCount; ++k) {
                bytes32 srcId = sourceIds[k];
                (bytes32 latestId, IArkEvidence.EvidenceRecord memory rec) = evidence.getLatestEvidence(sub, srcId);
                assertEq(latestId, handler.ghostLatestEvidenceId(sub, srcId), "latestEvidenceId diverged");
                if (latestId != bytes32(0)) {
                    assertTrue(rec.exists);
                    assertEq(rec.observedAt, handler.ghostLatestObservedAt(sub, srcId), "latest observedAt diverged");
                }
            }
        }
    }

    /// @notice Per docs/interfaces.md (Proposal lifecycle): several proposals may be Pending or
    ///         Challenged concurrently for one subject, but at most one proposal can ever finalize
    ///         per (subject, subjectVersion); once version moves, older proposals are superseded.
    ///         Additionally, because minAgreementBps > 5000, at most one target state can satisfy
    ///         the aggregation rule on any evidence snapshot.
    function invariant_atMostOneFinalizedPerSubjectVersionAndSinglePassingTarget() public view {
        uint256 n = handler.proposalCount();
        for (uint256 i; i < n; ++i) {
            bytes32 pid = handler.proposalIds(i);
            IArkStateEngine.Proposal memory p = engine.getProposal(pid);
            IArkStateEngine.StateRecord memory st = engine.getState(p.subjectId);

            assertLe(
                handler.ghostFinalizedPerVersion(p.subjectId, p.subjectVersion),
                1,
                "more than one proposal finalized for same (subject, version)"
            );
            if (p.status == IArkStateEngine.ProposalStatus.Finalized) {
                assertLt(p.subjectVersion, st.version, "finalized proposal version not < current subject version");
            }
        }

        // Strict majority (> 5000 bps) guarantees at most one target state passes simultaneously.
        for (uint256 s; s < 2; ++s) {
            bytes32 sub = subjects[s];
            uint256 passingTargets;
            for (uint256 stIdx; stIdx < 4; ++stIdx) {
                (bool passes,,,) = handler.recomputeAggregation(sub, states[stIdx]);
                if (passes) ++passingTargets;
            }
            assertLe(passingTargets, 1, "multiple target states passed strict-majority aggregation");
        }
    }

    /// @notice Replaying the handler's recorded EVM events (`StateInitialized` + `StateTransitioned`)
    ///         from scratch yields the exact on-chain `currentState`, `version`, `initialized`, and
    ///         `lastTransitionId` for every subject.
    function invariant_timelineRebuildableFromEvents() public view {
        bytes32[2] memory replayedState = [STATE_UNKNOWN, STATE_UNKNOWN];
        uint64[2] memory replayedVersion = [uint64(0), uint64(0)];
        bytes32[2] memory replayedLastId = [bytes32(0), bytes32(0)];
        bool[2] memory replayedInit = [false, false];

        uint256 initCount = handler.recordedInitCount();
        for (uint256 i; i < initCount; ++i) {
            ArkProtocolHandler.RecordedInit memory ev = handler.getRecordedInit(i);
            uint256 idx = ev.subjectId == subjects[0] ? 0 : 1;
            assertFalse(replayedInit[idx], "duplicate StateInitialized event for subject");
            assertEq(ev.initialState, STATE_UNKNOWN, "unexpected initialState in StateInitialized");
            replayedInit[idx] = true;
            replayedState[idx] = ev.initialState;
        }

        uint256 trCount = handler.recordedTransitionCount();
        for (uint256 j; j < trCount; ++j) {
            ArkProtocolHandler.RecordedTransition memory tr = handler.getRecordedTransition(j);
            uint256 idx = tr.subjectId == subjects[0] ? 0 : 1;
            assertTrue(replayedInit[idx], "StateTransitioned before StateInitialized");
            assertEq(tr.previousState, replayedState[idx], "event previousState mismatch");
            assertEq(tr.version, replayedVersion[idx] + 1, "event version did not increment by 1");
            replayedState[idx] = tr.newState;
            replayedVersion[idx] = tr.version;
            replayedLastId[idx] = tr.proposalId;
        }

        for (uint256 s; s < 2; ++s) {
            IArkStateEngine.StateRecord memory onChain = engine.getState(subjects[s]);
            assertEq(onChain.initialized, replayedInit[s], "replayed initialized mismatch");
            assertEq(onChain.currentState, replayedState[s], "replayed currentState mismatch");
            assertEq(onChain.version, replayedVersion[s], "replayed version mismatch");
            assertEq(onChain.lastTransitionId, replayedLastId[s], "replayed lastTransitionId mismatch");
        }
    }

    /// @notice Intended security property (security/review-pass3.md P3-02): every finalized
    ///         proposal must have spent at least `policy.challengePeriod` cumulative seconds in
    ///         `Pending` (challengeable) status so an allied junk challenge cannot consume the
    ///         original challenge deadline and lock out honest stakeholders.
    ///         KNOWN FAILURE ON BASE COMMIT b468d54 (P3-02): while Challenged, originalDeadline
    ///         keeps ticking and dismissChallenge only pushes challengeDeadline to max(deadline, now),
    ///         allowing finalization with < challengePeriod cumulative Pending seconds.
    function invariant_P3_02_finalizedProposalHadFullPendingChallengeWindow() public view {
        if (handler.ghostFinalizedWithShortPendingWindow()) {
            assertGe(
                handler.p302PendingSeconds(),
                handler.p302ChallengePeriod(),
                "P3-02: proposal finalized with cumulative Pending time < policy.challengePeriod"
            );
        }
    }
}
