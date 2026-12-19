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

/// @notice Narrow invariant handler designed for `fail_on_revert = true`. Every action checks
///         the documented preconditions first and invokes the protocol directly without `try/catch`:
///         any revert when preconditions hold fails the invariant campaign immediately.
contract ArkStrictHandler is CommonBase, StdCheats, StdUtils {
    struct SignedPayload {
        bytes32 evidenceHash;
        bytes32 outcome;
        uint64 observedAt;
        uint64 validUntil;
        uint256 nonce;
        bytes signature;
        bytes32 evidenceId;
        bool exists;
    }

    ArkRegistry public immutable REGISTRY;
    ArkEvidence public immutable EVIDENCE;
    ArkStateEngine public immutable ENGINE;

    address public immutable CREATOR;
    address public immutable RESOLVER;
    address public immutable RELAYER;

    bytes32 public immutable SUBJECT_ID;
    bytes32 public immutable POLICY_ID;
    bytes32[4] public states;
    bytes32[4] public sourceIds;
    uint256[4] public sourceKeys;
    address[4] public sourceSigners;

    uint256 internal nextNonce;

    bytes32[] public proposalIds;
    mapping(bytes32 proposalId => mapping(address challenger => bool challenged)) public challengedBy;
    mapping(bytes32 sourceId => uint64 latestObservedAt) public latestObservedAt;
    mapping(bytes32 sourceId => SignedPayload payload) internal lastSigned;

    bytes32 public expectedState;
    uint64 public expectedVersion;

    uint256 public callsSubmit;
    uint256 public callsReplay;
    uint256 public callsPropose;
    uint256 public callsChallenge;
    uint256 public callsResolve;
    uint256 public callsFinalize;
    uint256 public callsExpire;

    constructor(
        ArkRegistry registry_,
        ArkEvidence evidence_,
        ArkStateEngine engine_,
        address creator_,
        address resolver_,
        address relayer_,
        bytes32 subjectId_,
        bytes32 policyId_,
        bytes32[4] memory states_,
        bytes32[4] memory sourceIds_,
        uint256[4] memory sourceKeys_
    ) {
        REGISTRY = registry_;
        EVIDENCE = evidence_;
        ENGINE = engine_;
        CREATOR = creator_;
        RESOLVER = resolver_;
        RELAYER = relayer_;
        SUBJECT_ID = subjectId_;
        POLICY_ID = policyId_;
        states = states_;
        sourceIds = sourceIds_;
        sourceKeys = sourceKeys_;
        for (uint256 i; i < 4; ++i) {
            sourceSigners[i] = vm.addr(sourceKeys_[i]);
        }
        expectedState = states_[0];
    }

    /// @notice Submitting valid fresh signed evidence for 1 to 2 active sources of an active
    ///         subject must never revert.
    function submitFreshEvidence(
        uint256 sourceSeed,
        uint256 outcomeSeed,
        uint256 batchSeed,
        uint256 spanSeed,
        uint64 nonce
    ) external {
        IArkRegistry.Subject memory sub = REGISTRY.getSubject(SUBJECT_ID);
        if (!sub.active) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(sub.policyId);
        bytes32 current = ENGINE.getState(SUBJECT_ID).currentState;
        uint256 outcomeBase = outcomeSeed % 4;
        bytes32 outcome = states[outcomeBase];
        if (outcome == current) {
            outcome = states[(outcomeBase + 1) % 4];
        }

        uint256 sourceBase = sourceSeed % 4;
        uint256 batch = bound(batchSeed, 2, 4);
        for (uint256 b; b < batch; ++b) {
            uint256 srcIdx = (sourceBase + b) % 4;
            bytes32 srcId = sourceIds[srcIdx];
            IArkRegistry.Source memory src = REGISTRY.getSource(SUBJECT_ID, srcId);
            if (!src.active) continue;

            uint64 nowTs = _now();
            uint64 prevObs = latestObservedAt[srcId];
            if (nowTs <= prevObs) {
                vm.warp(uint256(prevObs) + 1);
                nowTs = _now();
            }
            if (nowTs <= src.activeSince) {
                vm.warp(uint256(src.activeSince) + 1);
                nowTs = _now();
            }

            uint64 span = uint64(bound(spanSeed, policy.challengePeriod, policy.evidenceTTL));
            uint64 validUntil = nowTs + span;
            uint256 itemNonce = uint256(nonce) + b;
            if (itemNonce > type(uint64).max) itemNonce = b;
            bytes32 h = keccak256(abi.encode("strict-ev", srcId, outcome, nowTs, itemNonce, nextNonce++));
            bytes memory sig = _sign(sourceKeys[srcIdx], srcId, h, outcome, nowTs, validUntil, itemNonce);

            vm.prank(RELAYER);
            bytes32 id = EVIDENCE.submitEvidence(SUBJECT_ID, srcId, h, outcome, nowTs, validUntil, itemNonce, sig);
            latestObservedAt[srcId] = nowTs;
            lastSigned[srcId] = SignedPayload({
                evidenceHash: h,
                outcome: outcome,
                observedAt: nowTs,
                validUntil: validUntil,
                nonce: itemNonce,
                signature: sig,
                evidenceId: id,
                exists: true
            });
            callsSubmit++;
        }
    }

    /// @notice Replaying an already-landed item while still inside its observation window and
    ///         current policy TTL must never revert and must return the same id with zero logs.
    function replayInWindowEvidence(uint256 sourceSeed) external {
        IArkRegistry.Subject memory sub = REGISTRY.getSubject(SUBJECT_ID);
        if (!sub.active) return;

        bytes32 srcId = sourceIds[sourceSeed % 4];
        SignedPayload storage p = lastSigned[srcId];
        if (!p.exists) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(sub.policyId);
        uint64 nowTs = _now();
        if (p.validUntil < nowTs) return;
        if (uint256(p.validUntil) - uint256(p.observedAt) > policy.evidenceTTL) return;

        vm.recordLogs();
        vm.prank(RELAYER);
        bytes32 returnedId = EVIDENCE.submitEvidence(
            SUBJECT_ID, srcId, p.evidenceHash, p.outcome, p.observedAt, p.validUntil, p.nonce, p.signature
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        require(returnedId == p.evidenceId, "replay returned different evidenceId");
        require(logs.length == 0, "replay emitted unexpected event");
        callsReplay++;
    }

    /// @notice Proposing when the subject is active, target != currentState, thresholds are met,
    ///         and the deterministic proposalId does not yet exist must never revert.
    function proposeIfEligible(uint256 outcomeSeed) external {
        IArkRegistry.Subject memory sub = REGISTRY.getSubject(SUBJECT_ID);
        if (!sub.active) return;

        IArkStateEngine.StateRecord memory st = ENGINE.getState(SUBJECT_ID);
        bytes32 toState = states[outcomeSeed % 4];
        if (toState == st.currentState) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(sub.policyId);
        (bool passes, bytes32 root) = _checkAggregation(toState, st.lastTransitionAt, policy);
        if (!passes) return;

        bytes32 expectedPid = keccak256(
            abi.encode(
                block.chainid,
                address(ENGINE),
                SUBJECT_ID,
                sub.policyId,
                st.version,
                st.currentState,
                toState,
                root
            )
        );
        if (ENGINE.getProposal(expectedPid).status != IArkStateEngine.ProposalStatus.None) return;

        vm.prank(RELAYER);
        bytes32 pid = ENGINE.proposeTransition(SUBJECT_ID, toState);
        require(pid == expectedPid, "proposalId formula mismatch");
        proposalIds.push(pid);
        callsPropose++;
    }

    /// @notice Challenging a Pending proposal before its original deadline by an eligible
    ///         stakeholder (not the resolver) who has not yet challenged must never revert.
    function challengeIfEligible(uint256 proposalSeed, uint256 actorSeed, bytes32 reasonHash) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Pending);
        IArkStateEngine.Proposal memory p = ENGINE.getProposal(pid);
        if (p.status != IArkStateEngine.ProposalStatus.Pending) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(p.policyId);
        uint64 originalDeadline = p.proposedAt + policy.challengePeriod;
        if (_now() >= originalDeadline) return;

        address[5] memory stakeholders = [CREATOR, sourceSigners[0], sourceSigners[1], sourceSigners[2], sourceSigners[3]];
        address challenger = stakeholders[actorSeed % 5];
        if (challenger == policy.resolver) return;
        if (challenger != CREATOR && REGISTRY.sourceOfSigner(SUBJECT_ID, challenger) == bytes32(0)) return;
        if (challengedBy[pid][challenger]) return;
        if (reasonHash == bytes32(0)) reasonHash = keccak256("strict-reason");

        vm.prank(challenger);
        ENGINE.challenge(pid, reasonHash);
        challengedBy[pid][challenger] = true;
        callsChallenge++;
    }

    /// @notice Resolving a Challenged proposal by the policy resolver within resolutionTimeout
    ///         must never revert.
    function resolveIfEligible(uint256 proposalSeed, bool uphold) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Challenged);
        IArkStateEngine.Proposal memory p = ENGINE.getProposal(pid);
        if (p.status != IArkStateEngine.ProposalStatus.Challenged) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(p.policyId);
        if (_now() > p.challengedAt + policy.resolutionTimeout) return;

        vm.prank(policy.resolver);
        if (uphold) {
            ENGINE.upholdChallenge(pid);
        } else {
            ENGINE.dismissChallenge(pid);
        }
        callsResolve++;
    }

    /// @notice Finalizing a Pending, non-superseded proposal for an active subject within
    ///         `[challengeDeadline, expiresAt]` whose finalize-time evidence passes all thresholds
    ///         must never revert.
    function finalizeIfEligible(uint256 proposalSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = _pickProposal(proposalSeed, IArkStateEngine.ProposalStatus.Pending);
        IArkStateEngine.Proposal memory p = ENGINE.getProposal(pid);
        if (p.status != IArkStateEngine.ProposalStatus.Pending) return;

        uint64 nowTs = _now();
        if (nowTs < p.challengeDeadline || nowTs > p.expiresAt) return;

        IArkRegistry.Subject memory sub = REGISTRY.getSubject(SUBJECT_ID);
        if (!sub.active) return;

        IArkStateEngine.StateRecord memory st = ENGINE.getState(SUBJECT_ID);
        if (st.version != p.subjectVersion || st.currentState != p.fromState || sub.policyId != p.policyId) return;

        IArkRegistry.Policy memory policy = REGISTRY.getPolicy(p.policyId);
        (bool passes,) = _checkAggregation(p.toState, st.lastTransitionAt, policy);
        if (!passes) return;

        vm.prank(RELAYER);
        ENGINE.finalize(pid);
        expectedState = p.toState;
        expectedVersion = st.version + 1;
        callsFinalize++;
    }

    /// @notice Expiring a Pending or Challenged proposal that is superseded or past its deadline
    ///         must never revert.
    function expireIfEligible(uint256 proposalSeed) external {
        if (proposalIds.length == 0) return;
        bytes32 pid = proposalIds[proposalSeed % proposalIds.length];
        IArkStateEngine.Proposal memory p = ENGINE.getProposal(pid);
        if (
            p.status != IArkStateEngine.ProposalStatus.Pending
                && p.status != IArkStateEngine.ProposalStatus.Challenged
        ) {
            return;
        }

        IArkRegistry.Subject memory sub = REGISTRY.getSubject(SUBJECT_ID);
        IArkStateEngine.StateRecord memory st = ENGINE.getState(SUBJECT_ID);
        bool superseded =
            st.version != p.subjectVersion || st.currentState != p.fromState || sub.policyId != p.policyId;

        uint64 nowTs = _now();
        bool expirable = superseded;
        if (!expirable && p.status == IArkStateEngine.ProposalStatus.Pending) {
            expirable = nowTs > p.expiresAt;
        } else if (!expirable && p.status == IArkStateEngine.ProposalStatus.Challenged) {
            IArkRegistry.Policy memory policy = REGISTRY.getPolicy(p.policyId);
            expirable = nowTs > p.challengedAt + policy.resolutionTimeout;
        }
        if (!expirable) return;

        vm.prank(RELAYER);
        ENGINE.expireProposal(pid);
        callsExpire++;
    }

    /// @notice Creator toggling subject active state must never revert (biased to stay mostly active).
    function setSubjectActive(uint8 mode) external {
        bool currentlyActive = REGISTRY.getSubject(SUBJECT_ID).active;
        bool desired = currentlyActive ? (mode % 8 != 0) : true;
        if (desired == currentlyActive) return;
        vm.prank(CREATOR);
        REGISTRY.setSubjectActive(SUBJECT_ID, desired);
    }

    /// @notice Advance timestamp forward.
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

    // ------------------------------------------------------------- internals

    function _pickProposal(uint256 seed, IArkStateEngine.ProposalStatus preferred) private view returns (bytes32) {
        uint256 len = proposalIds.length;
        uint256 start = seed % len;
        for (uint256 i; i < len; ++i) {
            bytes32 cand = proposalIds[(start + i) % len];
            if (ENGINE.getProposal(cand).status == preferred) return cand;
        }
        return proposalIds[start];
    }

    function _checkAggregation(bytes32 toState, uint64 lastTransitionAt, IArkRegistry.Policy memory policy)
        private
        view
        returns (bool passes, bytes32 evidenceRoot)
    {
        IArkRegistry.SourceInfo[] memory srcs = REGISTRY.getSubjectSources(SUBJECT_ID);
        uint256 sourceCount = srcs.length;
        bytes32[] memory countedIds = new bytes32[](sourceCount);
        address[] memory countedSigners = new address[](sourceCount);
        uint256 activeSources;
        uint256 participants;
        uint256 agreeing;
        uint64 nowTs = _now();

        for (uint256 i; i < sourceCount; ++i) {
            IArkRegistry.SourceInfo memory src = srcs[i];
            if (!src.active) continue;
            ++activeSources;

            (bytes32 evId, IArkEvidence.EvidenceRecord memory item) = EVIDENCE.getLatestEvidence(SUBJECT_ID, src.sourceId);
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
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) private view returns (bytes memory) {
        bytes32 digest =
            EVIDENCE.hashEvidence(SUBJECT_ID, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _now() private view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(vm.getBlockTimestamp());
    }
}
