// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {Vm} from "forge-std/Vm.sol";
import {ArkRegistry} from "../../../src/ArkRegistry.sol";
import {ArkEvidence} from "../../../src/ArkEvidence.sol";
import {ArkStateEngine} from "../../../src/ArkStateEngine.sol";
import {IArkRegistry} from "../../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../../src/interfaces/IArkStateEngine.sol";

/// @notice Stateful invariant handler driving ARK Protocol with bounded actors (creator, resolver,
///         5 source signers, outsider) across multiple subjects and full proposal lifecycles.
///         Designed for `fail_on_revert = false`: actions may revert naturally (e.g. stale
///         evidence, outsider/resolver challenge attempts, premature finalize) while ghost
///         variables track every observed state change and emitted EVM event.
contract ArkProtocolHandler is CommonBase, StdCheats, StdUtils {
    struct LastPayload {
        bytes32 evidenceHash;
        bytes32 outcome;
        uint64 observedAt;
        uint64 validUntil;
        uint256 nonce;
        bytes signature;
        bytes32 evidenceId;
        bool exists;
    }

    struct RecordedInit {
        bytes32 subjectId;
        bytes32 initialState;
    }

    struct RecordedTransition {
        bytes32 subjectId;
        bytes32 proposalId;
        bytes32 previousState;
        bytes32 newState;
        uint64 version;
        bytes32 evidenceRoot;
        uint8 agreeing;
        uint8 participants;
    }

    ArkRegistry public immutable REGISTRY;
    ArkEvidence public immutable EVIDENCE;
    ArkStateEngine public immutable ENGINE;

    address public immutable CREATOR;
    address public immutable RESOLVER;
    address public immutable OUTSIDER;

    bytes32 public immutable SCHEMA_ID;
    bytes32[4] public states;
    bytes32[2] public subjects;
    uint256[2] public subjectSourceCounts;

    bytes32[5] public sourceIds;
    uint256[5] public sourceKeys;
    address[5] public sourceSigners;
    address[8] public actors;

    uint256 internal nextNonce;

    // ------------------------------------------------------------- ghost state

    bytes32[] public proposalIds;
    mapping(bytes32 proposalId => bool tracked) public proposalTracked;

    mapping(bytes32 subjectId => bytes32 state) public ghostExpectedState;
    mapping(bytes32 subjectId => uint64 version) public ghostExpectedVersion;
    mapping(bytes32 subjectId => uint64 version) public ghostMaxVersionSeen;
    mapping(bytes32 subjectId => uint256 count) public ghostTransitionCount;
    mapping(bytes32 subjectId => mapping(uint64 version => uint256 finalizedCount)) public ghostFinalizedPerVersion;

    mapping(bytes32 subjectId => mapping(bytes32 sourceId => uint64 observedAt)) public ghostLatestObservedAt;
    mapping(bytes32 subjectId => mapping(bytes32 sourceId => bytes32 evidenceId)) public ghostLatestEvidenceId;
    mapping(bytes32 subjectId => mapping(bytes32 sourceId => LastPayload payload)) internal lastPayloads;

    mapping(bytes32 proposalId => mapping(address challenger => uint256 count)) public ghostChallengerCount;
    mapping(bytes32 proposalId => uint64 pendingSince) public ghostPendingSince;
    mapping(bytes32 proposalId => uint64 pendingAccumulated) public ghostPendingAccumulated;

    bool public ghostVersionDecreased;
    bool public ghostVersionJumpInvalid;
    bool public ghostStateChangedOutsideFinalize;
    bool public ghostFinalizedBeforeDeadline;
    bool public ghostFinalizedWhileChallenged;
    bool public ghostFinalizedFromNonPending;
    bool public ghostFinalizedAfterExpiry;
    bool public ghostFinalizedWithoutThresholds;
    bool public ghostResolverChallenged;
    bool public ghostUnauthorizedChallenged;
    bool public ghostDuplicateChallenger;
    bool public ghostObservedAtNotStrictlyIncreasing;
    bool public ghostReplayMutatedState;

    // Tracked for security/review-pass3.md P3-02 (allied challenge window lockout).
    bool public ghostFinalizedWithShortPendingWindow;
    bytes32 public p302ProposalId;
    uint64 public p302PendingSeconds;
    uint32 public p302ChallengePeriod;

    // Action success counters for campaign telemetry.
    uint256 public countSubmitHonest;
    uint256 public countSubmitDissent;
    uint256 public countSubmitStale;
    uint256 public countReplay;
    uint256 public countPropose;
    uint256 public countChallenge;
    uint256 public countUphold;
    uint256 public countDismiss;
    uint256 public countFinalize;
    uint256 public countExpire;

    RecordedInit[] internal recordedInits;
    RecordedTransition[] internal recordedTransitions;

    bytes32 private constant _TOPIC_STATE_INITIALIZED = keccak256("StateInitialized(bytes32,bytes32)");
    bytes32 private constant _TOPIC_STATE_TRANSITIONED =
        keccak256("StateTransitioned(bytes32,bytes32,address,bytes32,bytes32,uint64,bytes32,bytes32[],uint8,uint8)");

    constructor(
        ArkRegistry registry_,
        ArkEvidence evidence_,
        ArkStateEngine engine_,
        address creator_,
        address resolver_,
        address outsider_,
        bytes32 schemaId_,
        bytes32[4] memory states_,
        bytes32[2] memory subjects_,
        bytes32[5] memory sourceIds_,
        uint256[5] memory sourceKeys_
    ) {
        REGISTRY = registry_;
        EVIDENCE = evidence_;
        ENGINE = engine_;
        CREATOR = creator_;
        RESOLVER = resolver_;
        OUTSIDER = outsider_;
        SCHEMA_ID = schemaId_;
        states = states_;
        subjects = subjects_;
        subjectSourceCounts[0] = 4;
        subjectSourceCounts[1] = 5;
        sourceIds = sourceIds_;
        sourceKeys = sourceKeys_;

        actors[0] = creator_;
        actors[1] = resolver_;
        actors[2] = outsider_;
        for (uint256 i; i < 5; ++i) {
            sourceSigners[i] = vm.addr(sourceKeys_[i]);
            actors[3 + i] = sourceSigners[i];
        }

        for (uint256 s; s < 2; ++s) {
            ghostExpectedState[subjects_[s]] = states_[0];
            ghostExpectedVersion[subjects_[s]] = 0;
            ghostMaxVersionSeen[subjects_[s]] = 0;
        }
    }

    // ------------------------------------------------------------- actions

    /// @notice Submit valid fresh evidence for 1 to 3 sources of a subject toward a non-current
    ///         target state so quorum is reached frequently across the campaign.
    function submitEvidenceHonest(
        uint256 subjectSeed,
        uint256 sourceSeed,
        uint256 outcomeSeed,
        uint256 batchSeed,
        uint256 validitySeed,
        uint64 nonce
    ) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        uint256 srcCount = subjectSourceCounts[sIdx];
        bytes32 current = ENGINE.getState(sub).currentState;

        uint256 outcomeBase = outcomeSeed % 4;
        bytes32 outcome = states[outcomeBase];
        if (outcome == current) {
            outcome = states[(outcomeBase + 1) % 4];
        }

        uint256 sourceBase = sourceSeed % srcCount;
        uint256 batch = bound(batchSeed, 2, srcCount);
        for (uint256 b; b < batch; ++b) {
            uint256 srcIdx = (sourceBase + b) % srcCount;
            uint256 itemNonce = uint256(nonce) + b;
            if (itemNonce > type(uint64).max) itemNonce = b;
            _submitForSource(sub, srcIdx, outcome, validitySeed, itemNonce, false);
        }
    }

    /// @notice Submit dissenting evidence (opposing a live proposal's target state or current
    ///         state) to exercise challenge-window dissent and finalize re-check blocks.
    function submitEvidenceDissenting(
        uint256 subjectSeed,
        uint256 sourceSeed,
        uint256 validitySeed,
        uint64 nonce
    ) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        uint256 srcIdx = sourceSeed % subjectSourceCounts[sIdx];
        bytes32 current = ENGINE.getState(sub).currentState;

        bytes32 targetToOppose = current;
        for (uint256 i = proposalIds.length; i > 0; --i) {
            IArkStateEngine.Proposal memory p = ENGINE.getProposal(proposalIds[i - 1]);
            if (
                p.subjectId == sub
                    && (
                        p.status == IArkStateEngine.ProposalStatus.Pending
                            || p.status == IArkStateEngine.ProposalStatus.Challenged
                    )
            ) {
                targetToOppose = p.toState;
                break;
            }
        }
        bytes32 dissent = targetToOppose == states[1] ? states[2] : states[1];
        _submitForSource(sub, srcIdx, dissent, validitySeed, uint256(nonce), true);
    }

    /// @notice Attempt to submit stale or expired evidence (observedAt <= latest or validUntil < now).
    function submitEvidenceStale(uint256 subjectSeed, uint256 sourceSeed, uint64 backOffset, uint64 nonce) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        uint256 srcIdx = sourceSeed % subjectSourceCounts[sIdx];
        bytes32 srcId = sourceIds[srcIdx];

        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);
        uint64 prevObs = ghostLatestObservedAt[sub][srcId];
        uint64 nowTs = _now();

        uint64 obs = prevObs > 0 ? prevObs - uint64(bound(uint256(backOffset), 0, prevObs > 5 ? 5 : prevObs)) : nowTs;
        uint64 validUntil = prevObs > 0 ? nowTs + 30 : (nowTs > 1 ? nowTs - 1 : 0);
        bytes32 h = keccak256(abi.encode("stale", sub, srcId, obs, nonce, nextNonce++));
        bytes memory sig = _sign(sourceKeys[srcIdx], sub, srcId, h, states[1], obs, validUntil, uint256(nonce));

        try EVIDENCE.submitEvidence(sub, srcId, h, states[1], obs, validUntil, uint256(nonce), sig) returns (bytes32 id)
        {
            countSubmitStale++;
            _onEvidenceAccepted(sub, srcId, id, obs);
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Replay the last recorded signed evidence item for (subject, source).
    function replayEvidence(uint256 subjectSeed, uint256 sourceSeed) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        uint256 srcIdx = sourceSeed % subjectSourceCounts[sIdx];
        bytes32 srcId = sourceIds[srcIdx];

        LastPayload storage p = lastPayloads[sub][srcId];
        if (!p.exists) return;

        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);
        bytes32 latestBefore = EVIDENCE.latestEvidenceId(sub, srcId);
        vm.recordLogs();
        vm.prank(OUTSIDER);
        try EVIDENCE.submitEvidence(
            sub, srcId, p.evidenceHash, p.outcome, p.observedAt, p.validUntil, p.nonce, p.signature
        ) returns (bytes32 returnedId) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            countReplay++;
            if (returnedId != p.evidenceId || logs.length != 0 || EVIDENCE.latestEvidenceId(sub, srcId) != latestBefore)
            {
                ghostReplayMutatedState = true;
            }
        } catch {
            vm.getRecordedLogs();
        }

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Attempt to propose a state transition for a subject (preferring an eligible target
    ///         most of the time while still probing arbitrary states).
    function propose(uint256 subjectSeed, uint256 outcomeSeed, uint256 actorSeed) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        address actor = actors[actorSeed % actors.length];

        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);
        uint256 outcomeBase = outcomeSeed % 4;
        bytes32 toState = states[outcomeBase];
        if (outcomeBase != 0) {
            IArkRegistry.Subject memory subInfo = REGISTRY.getSubject(sub);
            IArkRegistry.Policy memory policy = REGISTRY.getPolicy(subInfo.policyId);
            for (uint256 i; i < 4; ++i) {
                bytes32 cand = states[(outcomeBase + i) % 4];
                if (cand == beforeState.currentState) continue;
                (bool passes,,,) = _recomputeAggregation(sub, cand, beforeState.lastTransitionAt, policy);
                if (passes) {
                    toState = cand;
                    break;
                }
            }
        }

        vm.recordLogs();
        vm.prank(actor);
        try ENGINE.proposeTransition(sub, toState) returns (bytes32 pid) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            _recordEngineLogs(logs);
            countPropose++;
            if (!proposalTracked[pid]) {
                proposalTracked[pid] = true;
                proposalIds.push(pid);
                ghostPendingSince[pid] = _now();
                ghostPendingAccumulated[pid] = 0;
            }
        } catch {
            vm.getRecordedLogs();
        }

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Attempt to challenge a proposal (probes both eligible stakeholders and adversarial
    ///         actors including the policy resolver and outsider).
    function challenge(uint256 proposalSeed, uint256 actorSeed, bytes32 reasonHash) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Pending);
        IArkStateEngine.Proposal memory pre = ENGINE.getProposal(pid);
        bytes32 sub = pre.subjectId;

        address actor;
        if (actorSeed % 4 == 0) {
            // Adversarial probe: resolver or outsider (must always revert UnauthorizedChallenger).
            actor = (actorSeed % 8 == 0) ? RESOLVER : OUTSIDER;
        } else {
            uint256 srcCount = sub == subjects[0] ? subjectSourceCounts[0] : subjectSourceCounts[1];
            uint256 pick = actorSeed % (srcCount + 1);
            actor = pick == 0 ? CREATOR : sourceSigners[pick - 1];
        }
        if (reasonHash == bytes32(0)) reasonHash = keccak256("reason");

        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);
        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(pre.policyId);
        bool isStakeholder = (actor == CREATOR || REGISTRY.sourceOfSigner(sub, actor) != bytes32(0));

        vm.prank(actor);
        try ENGINE.challenge(pid, reasonHash) {
            countChallenge++;
            if (actor == policy.resolver) {
                ghostResolverChallenged = true;
            }
            if (!isStakeholder) {
                ghostUnauthorizedChallenged = true;
            }
            ghostChallengerCount[pid][actor] += 1;
            if (ghostChallengerCount[pid][actor] > 1) {
                ghostDuplicateChallenger = true;
            }
            uint64 nowTs = _now();
            if (nowTs >= ghostPendingSince[pid]) {
                ghostPendingAccumulated[pid] += nowTs - ghostPendingSince[pid];
            }
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Attempt to uphold a challenge (prefers Challenged proposals and resolver).
    function uphold(uint256 proposalSeed, uint256 actorSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Challenged);
        address actor = (actorSeed % 5 == 0) ? actors[actorSeed % actors.length] : RESOLVER;
        bytes32 sub = ENGINE.getProposal(pid).subjectId;
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);

        vm.prank(actor);
        try ENGINE.upholdChallenge(pid) {
            countUphold++;
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Attempt to dismiss a challenge (prefers Challenged proposals and resolver).
    function dismiss(uint256 proposalSeed, uint256 actorSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Challenged);
        address actor = (actorSeed % 5 == 0) ? actors[actorSeed % actors.length] : RESOLVER;
        bytes32 sub = ENGINE.getProposal(pid).subjectId;
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);

        vm.prank(actor);
        try ENGINE.dismissChallenge(pid) {
            countDismiss++;
            ghostPendingSince[pid] = _now();
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Attempt to finalize a proposal, re-computing finalize-time thresholds independently
    ///         before the call and validating all postconditions + emitted events on success.
    function finalize(uint256 proposalSeed, uint256 actorSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Pending);
        address actor = actors[actorSeed % actors.length];

        IArkStateEngine.Proposal memory pre = ENGINE.getProposal(pid);
        bytes32 sub = pre.subjectId;
        IArkStateEngine.StateRecord memory preState = ENGINE.getState(sub);
        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(pre.policyId);
        uint64 nowTs = _now();

        (bool thresholdsMet, bytes32 expectedRoot, uint256 expectedParticipants, uint256 expectedAgreeing) =
            _recomputeAggregation(sub, pre.toState, preState.lastTransitionAt, policy);

        vm.recordLogs();
        vm.prank(actor);
        try ENGINE.finalize(pid) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            countFinalize++;

            if (pre.status == IArkStateEngine.ProposalStatus.Challenged) {
                ghostFinalizedWhileChallenged = true;
            }
            if (pre.status != IArkStateEngine.ProposalStatus.Pending) {
                ghostFinalizedFromNonPending = true;
            }
            if (nowTs < pre.challengeDeadline) {
                ghostFinalizedBeforeDeadline = true;
            }
            if (nowTs > pre.expiresAt) {
                ghostFinalizedAfterExpiry = true;
            }

            uint64 totalPending = ghostPendingAccumulated[pid]
                + (nowTs >= ghostPendingSince[pid] ? nowTs - ghostPendingSince[pid] : 0);
            if (totalPending < policy.challengePeriod && !ghostFinalizedWithShortPendingWindow) {
                ghostFinalizedWithShortPendingWindow = true;
                p302ProposalId = pid;
                p302PendingSeconds = totalPending;
                p302ChallengePeriod = policy.challengePeriod;
            }

            uint256 transitionsBefore = recordedTransitions.length;
            _recordEngineLogs(logs);

            if (!thresholdsMet || recordedTransitions.length != transitionsBefore + 1) {
                ghostFinalizedWithoutThresholds = true;
            } else {
                RecordedTransition storage rec = recordedTransitions[transitionsBefore];
                if (
                    rec.evidenceRoot != expectedRoot || rec.participants != expectedParticipants
                        || rec.agreeing != expectedAgreeing
                ) {
                    ghostFinalizedWithoutThresholds = true;
                }
            }

            IArkStateEngine.StateRecord memory postState = ENGINE.getState(sub);
            if (postState.version < preState.version) {
                ghostVersionDecreased = true;
            }
            if (postState.version != preState.version + 1) {
                ghostVersionJumpInvalid = true;
            }
            if (postState.version > ghostMaxVersionSeen[sub]) {
                ghostMaxVersionSeen[sub] = postState.version;
            }

            ghostExpectedState[sub] = postState.currentState;
            ghostExpectedVersion[sub] = postState.version;
            ghostTransitionCount[sub] += 1;
            ghostFinalizedPerVersion[sub][pre.subjectVersion] += 1;
        } catch {
            vm.getRecordedLogs();
        }
    }

    /// @notice Attempt to expire a proposal (prefers live Pending/Challenged proposals).
    function expire(uint256 proposalSeed, uint256 actorSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickLiveProposal(proposalSeed);
        address actor = actors[actorSeed % actors.length];
        bytes32 sub = ENGINE.getProposal(pid).subjectId;
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);

        vm.prank(actor);
        try ENGINE.expireProposal(pid) {
            countExpire++;
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Advance block.timestamp forward with short steps inside challenge/resolution
    ///         windows, medium steps across deadlines, and long steps past expiry.
    function warpTime(uint256 deltaSeed, uint8 mode) external {
        uint256 bucket = mode % 10;
        uint256 delta;
        if (bucket < 5) {
            delta = bound(deltaSeed, 1, 20);
        } else if (bucket < 8) {
            delta = bound(deltaSeed, 21, 65);
        } else {
            delta = bound(deltaSeed, 66, 260);
        }
        vm.warp(vm.getBlockTimestamp() + delta);
    }

    /// @notice Deactivate or reactivate a subject (biased to keep subjects mostly active so
    ///         transitions occur frequently while still testing deactivation pauses).
    function toggleSubjectActive(uint256 subjectSeed, uint8 mode, uint256 actorSeed) external {
        bytes32 sub = subjects[subjectSeed % 2];
        address actor = (actorSeed % 5 == 0) ? OUTSIDER : CREATOR;
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);

        bool currentlyActive = REGISTRY.getSubject(sub).active;
        bool desired = currentlyActive ? (mode % 8 != 0) : true;
        if (actor == CREATOR && desired == currentlyActive) return;

        vm.prank(actor);
        try REGISTRY.setSubjectActive(sub, desired) {} catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    /// @notice Occasionally deactivate or reactivate a single source to test activeSince and
    ///         finalize-time source authorization re-checks. Skips no-op reconfigurations so
    ///         activeSince is only bumped on genuine state transitions.
    function toggleSourceActive(uint256 subjectSeed, uint256 sourceSeed, uint8 mode) external {
        uint256 sIdx = subjectSeed % 2;
        bytes32 sub = subjects[sIdx];
        uint256 srcIdx = sourceSeed % subjectSourceCounts[sIdx];
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);

        bool currentlyActive = REGISTRY.getSource(sub, sourceIds[srcIdx]).active;
        bool desired = currentlyActive ? (mode % 10 != 0) : true;
        if (desired == currentlyActive) return;

        vm.prank(CREATOR);
        try REGISTRY.configureSource(sub, sourceIds[srcIdx], sourceSigners[srcIdx], desired) {} catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    // ------------------------------------------------------------- view helpers

    function proposalCount() external view returns (uint256) {
        return proposalIds.length;
    }

    function recordedInitCount() external view returns (uint256) {
        return recordedInits.length;
    }

    function getRecordedInit(uint256 index) external view returns (RecordedInit memory) {
        return recordedInits[index];
    }

    function recordedTransitionCount() external view returns (uint256) {
        return recordedTransitions.length;
    }

    function getRecordedTransition(uint256 index) external view returns (RecordedTransition memory) {
        return recordedTransitions[index];
    }

    /// @notice Expose the independent aggregation check for invariants (e.g., strict-majority
    ///         uniqueness across competing target states).
    function recomputeAggregation(bytes32 subjectId, bytes32 toState)
        external
        view
        returns (bool passes, bytes32 root, uint256 participants, uint256 agreeing)
    {
        IArkRegistry.Subject memory sub = REGISTRY.getSubject(subjectId);
        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(sub.policyId);
        IArkStateEngine.StateRecord memory st = ENGINE.getState(subjectId);
        return _recomputeAggregation(subjectId, toState, st.lastTransitionAt, policy);
    }

    // ------------------------------------------------------------- internals

    /// @dev Prefer picking a proposal matching `preferredStatus` (~80% of calls) so lifecycle
    ///      transitions (challenge, resolve, finalize) fire deeply, while still probing arbitrary
    ///      statuses on ~20% of calls.
    function _pickProposal(uint256 seed, IArkStateEngine.ProposalStatus preferredStatus)
        private
        view
        returns (bytes32)
    {
        uint256 len = proposalIds.length;
        uint256 start = seed % len;
        if (seed % 5 == 0) {
            return proposalIds[start];
        }
        for (uint256 i; i < len; ++i) {
            bytes32 cand = proposalIds[(start + i) % len];
            if (ENGINE.getProposal(cand).status == preferredStatus) {
                return cand;
            }
        }
        return proposalIds[start];
    }

    function _pickLiveProposal(uint256 seed) private view returns (bytes32) {
        uint256 len = proposalIds.length;
        uint256 start = seed % len;
        if (seed % 5 == 0) {
            return proposalIds[start];
        }
        for (uint256 i; i < len; ++i) {
            bytes32 cand = proposalIds[(start + i) % len];
            IArkStateEngine.ProposalStatus st = ENGINE.getProposal(cand).status;
            if (st == IArkStateEngine.ProposalStatus.Pending || st == IArkStateEngine.ProposalStatus.Challenged) {
                return cand;
            }
        }
        return proposalIds[start];
    }

    function _submitForSource(
        bytes32 sub,
        uint256 srcIdx,
        bytes32 outcome,
        uint256 validitySeed,
        uint256 nonce,
        bool isDissent
    ) private {
        bytes32 srcId = sourceIds[srcIdx];
        IArkStateEngine.StateRecord memory beforeState = ENGINE.getState(sub);
        IArkRegistry.Subject memory subjectInfo = REGISTRY.getSubject(sub);
        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(subjectInfo.policyId);

        uint64 nowTs = _now();
        uint64 prevObs = ghostLatestObservedAt[sub][srcId];
        if (nowTs <= prevObs) {
            vm.warp(uint256(prevObs) + 1);
            nowTs = _now();
        }

        uint64 span = uint64(bound(validitySeed, policy.challengePeriod, policy.evidenceTTL));
        uint64 validUntil = nowTs + span;
        bytes32 h = keccak256(abi.encode("ev", sub, srcId, outcome, nowTs, nonce, nextNonce++));
        bytes memory sig = _sign(sourceKeys[srcIdx], sub, srcId, h, outcome, nowTs, validUntil, nonce);

        vm.prank(OUTSIDER);
        try EVIDENCE.submitEvidence(sub, srcId, h, outcome, nowTs, validUntil, nonce, sig) returns (bytes32 id) {
            if (isDissent) {
                countSubmitDissent++;
            } else {
                countSubmitHonest++;
            }
            _onEvidenceAccepted(sub, srcId, id, nowTs);
            lastPayloads[sub][srcId] = LastPayload({
                evidenceHash: h,
                outcome: outcome,
                observedAt: nowTs,
                validUntil: validUntil,
                nonce: nonce,
                signature: sig,
                evidenceId: id,
                exists: true
            });
        } catch {}

        _assertStateUnchanged(sub, beforeState);
    }

    function _onEvidenceAccepted(bytes32 sub, bytes32 srcId, bytes32 id, uint64 observedAt) private {
        bytes32 prevId = ghostLatestEvidenceId[sub][srcId];
        uint64 prevObs = ghostLatestObservedAt[sub][srcId];
        if (prevId != bytes32(0) && id != prevId && observedAt <= prevObs) {
            ghostObservedAtNotStrictlyIncreasing = true;
        }
        bytes32 currentLatest = EVIDENCE.latestEvidenceId(sub, srcId);
        if (currentLatest != bytes32(0)) {
            uint64 currentObs = EVIDENCE.getEvidence(currentLatest).observedAt;
            if (prevId != bytes32(0) && currentLatest != prevId && currentObs <= prevObs) {
                ghostObservedAtNotStrictlyIncreasing = true;
            }
            ghostLatestEvidenceId[sub][srcId] = currentLatest;
            ghostLatestObservedAt[sub][srcId] = currentObs;
        }
    }

    function _assertStateUnchanged(bytes32 sub, IArkStateEngine.StateRecord memory beforeState) private {
        IArkStateEngine.StateRecord memory afterState = ENGINE.getState(sub);
        if (afterState.currentState != beforeState.currentState || afterState.version != beforeState.version) {
            ghostStateChangedOutsideFinalize = true;
        }
        if (afterState.version < ghostMaxVersionSeen[sub]) {
            ghostVersionDecreased = true;
        }
    }

    function _recordEngineLogs(Vm.Log[] memory logs) private {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(ENGINE) || logs[i].topics.length == 0) continue;
            bytes32 topic0 = logs[i].topics[0];
            if (topic0 == _TOPIC_STATE_INITIALIZED) {
                bytes32 subjectId = logs[i].topics[1];
                bytes32 initialState = abi.decode(logs[i].data, (bytes32));
                recordedInits.push(RecordedInit({subjectId: subjectId, initialState: initialState}));
            } else if (topic0 == _TOPIC_STATE_TRANSITIONED) {
                bytes32 subjectId = logs[i].topics[1];
                bytes32 proposalId = logs[i].topics[2];
                (
                    bytes32 previousState,
                    bytes32 newState,
                    uint64 version,
                    bytes32 evidenceRoot,
                    ,
                    uint8 agreeing,
                    uint8 participants
                ) = abi.decode(logs[i].data, (bytes32, bytes32, uint64, bytes32, bytes32[], uint8, uint8));
                recordedTransitions.push(
                    RecordedTransition({
                        subjectId: subjectId,
                        proposalId: proposalId,
                        previousState: previousState,
                        newState: newState,
                        version: version,
                        evidenceRoot: evidenceRoot,
                        agreeing: agreeing,
                        participants: participants
                    })
                );
            }
        }
    }

    /// @dev Independent implementation of the normative aggregation rule in docs/interfaces.md.
    function _recomputeAggregation(
        bytes32 subjectId,
        bytes32 toState,
        uint64 lastTransitionAt,
        IArkRegistry.Policy memory policy
    ) private view returns (bool passes, bytes32 evidenceRoot, uint256 participants, uint256 agreeing) {
        IArkRegistry.SourceInfo[] memory srcs = REGISTRY.getSubjectSources(subjectId);
        uint256 sourceCount = srcs.length;
        bytes32[] memory countedIds = new bytes32[](sourceCount);
        address[] memory countedSigners = new address[](sourceCount);
        uint256 activeSources;
        uint64 nowTs = _now();

        for (uint256 i; i < sourceCount; ++i) {
            IArkRegistry.SourceInfo memory src = srcs[i];
            if (!src.active) continue;
            ++activeSources;

            (bytes32 evId, IArkEvidence.EvidenceRecord memory item) = EVIDENCE.getLatestEvidence(subjectId, src.sourceId);
            if (!item.exists || item.signer != src.signer) continue;
            if (item.observedAt <= lastTransitionAt || item.observedAt <= src.activeSince) continue;
            if (item.validUntil < nowTs || uint256(item.validUntil) - uint256(item.observedAt) > policy.evidenceTTL) {
                continue;
            }

            bool dup;
            for (uint256 j; j < participants; ++j) {
                if (countedSigners[j] == item.signer) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;

            countedSigners[participants] = item.signer;
            countedIds[participants] = evId;
            ++participants;
            if (item.outcome == toState) ++agreeing;
        }

        bytes32[] memory trimmed = new bytes32[](participants);
        for (uint256 k; k < participants; ++k) {
            trimmed[k] = countedIds[k];
        }
        evidenceRoot = keccak256(abi.encode(trimmed));

        passes = participants >= policy.minParticipants
            && (policy.minParticipationBps == 0 || participants * 10_000 >= activeSources * policy.minParticipationBps)
            && agreeing >= policy.minAgreeing && agreeing * 10_000 >= participants * policy.minAgreementBps;
    }

    function _sign(
        uint256 key,
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) private view returns (bytes memory) {
        bytes32 digest =
            EVIDENCE.hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _now() private view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(vm.getBlockTimestamp());
    }
}
