// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "./interfaces/IArkStateEngine.sol";
import {IArkVerifier} from "./interfaces/IArkVerifier.sol";

/// @title ArkStateEngine
/// @notice Evidence -> Policy -> State Transition, with a stakeholder challenge window, a
///         resolver timeout and a re-check of the evidence at finalization.
/// @dev Aggregation rule (no proposer choice of evidence), applied at propose AND at finalize:
///      For every active source of the subject, the engine reads that source's latest evidence and
///      counts it if it is (a) signed by the source's current signer, (b) observed strictly after
///      both the last finalized transition and the source's `activeSince`, (c) still valid
///      (`validUntil >= now`) and (d) within the current policy TTL. Counted evidence is the
///      participant set; evidence whose outcome equals the target state is the agreeing set.
///      The set passes iff participants >= minParticipants,
///      participants * 10_000 >= activeSources * minParticipationBps (0 disables),
///      agreeing >= minAgreeing and agreeing * 10_000 >= participants * minAgreementBps
///      (bps > 5000, so at most one target state can pass at a time). The loop is bounded by
///      MAX_SOURCES_PER_SUBJECT (16).
///
///      `finalize` re-runs the rule over the evidence on record at that moment, so dissent reported
///      during the challenge window, expired evidence and revoked sources are taken into account
///      without a challenge. If the finalize-time evidence root differs from the proposal's, the
///      policy verifier (if any) is called again on the finalize-time set.
///
///      Lifecycle (`D = proposedAt + challengePeriod + pausedDuration`, where `pausedDuration` is
///      the cumulative time spent in `Challenged` status across prior dismissals):
///      Pending --(challenge by a stakeholder, once per stakeholder, now < D)--> Challenged
///      Challenged --(uphold, resolver, now <= challengedAt + resolutionTimeout)--> Rejected
///      Challenged --(dismiss, resolver, same window)--> Pending,
///                     pausedDuration += now - challengedAt,
///                     challengeDeadline = max(proposedAt + challengePeriod + pausedDuration, now),
///                     expiresAt = challengeDeadline + min(evidenceTTL, _MAX_FINALIZE_GRACE)
///      Challenged --(anyone, after resolutionTimeout)--> Expired(ResolverTimeout)
///      Pending --(anyone, challengeDeadline <= now <= expiresAt, evidence still passes)--> Finalized
///      Pending --(anyone, now > expiresAt, or now >= challengeDeadline and aggregation fails)
///                 --> Expired(FinalizationWindowElapsed)
///      Pending|Challenged --(anyone, version or policy moved)--> Expired(Superseded)
///      Pausing the challenge clock guarantees every honest stakeholder the full `challengePeriod`
///      of `Pending` time even when an allied key submits a junk challenge. For a fixed stakeholder
///      set of K eligible challengers (K <= 17: the subject creator plus up to 16 active source
///      signers, excluding the resolver), finalization is delayed by at most
///      `challengePeriod + K * resolutionTimeout` after proposing.
contract ArkStateEngine is IArkStateEngine {
    /// @notice Gas forwarded to an external verifier.
    uint256 public constant VERIFIER_GAS_LIMIT = 150_000;
    /// @dev Gas kept back after the verifier call for bookkeeping. With the 63/64 rule the caller
    ///      must hold at least `VERIFIER_GAS_LIMIT * 64 / 63 + reserve` before the call.
    uint256 private constant _VERIFIER_GAS_RESERVE = 10_000;
    /// @dev Upper bound on the post-deadline finalization grace (`expiresAt - challengeDeadline`).
    ///      Bounds long-TTL policies so an unfinalized proposal cannot remain dormant for days.
    uint32 private constant _MAX_FINALIZE_GRACE = 1 hours;

    IArkRegistry public immutable registry;
    IArkEvidence public immutable evidence;

    mapping(bytes32 subjectId => StateRecord) private _states;
    mapping(bytes32 proposalId => Proposal) private _proposals;
    /// @dev Stakeholders that already challenged a proposal; each may challenge it once.
    mapping(bytes32 proposalId => mapping(address challenger => bool)) private _challengers;
    /// @dev Cumulative seconds a proposal spent in `Challenged` status prior to dismissals.
    mapping(bytes32 proposalId => uint64) private _pausedDuration;

    constructor(address registry_, address evidence_) {
        if (registry_ == address(0) || evidence_ == address(0)) revert InvalidModule();
        if (address(IArkEvidence(evidence_).registry()) != registry_) revert InvalidModule();
        registry = IArkRegistry(registry_);
        evidence = IArkEvidence(evidence_);
    }

    // ------------------------------------------------------------ initialize

    /// @notice Materializes a subject's state record. Idempotent. Called implicitly on the first
    ///         proposal; exposed so indexers can see `StateInitialized` early if desired.
    function initializeSubject(bytes32 subjectId) external {
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.exists) revert SubjectNotFound(subjectId);
        _initialize(subjectId, subject.schemaId);
    }

    // --------------------------------------------------------------- propose

    /// @notice Proposes moving `subjectId` to `toState`, using all eligible evidence on record.
    function proposeTransition(bytes32 subjectId, bytes32 toState) external returns (bytes32 proposalId) {
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.exists) revert SubjectNotFound(subjectId);
        if (!subject.active) revert SubjectNotActive(subjectId);
        _initialize(subjectId, subject.schemaId);

        StateRecord storage state = _states[subjectId];
        bytes32 fromState = state.currentState;
        if (toState == fromState || !registry.isValidState(subject.schemaId, toState)) {
            revert InvalidTargetState(toState);
        }

        IArkRegistry.Policy memory policy = registry.getPolicy(subject.policyId);
        (bytes32[] memory evidenceIds, uint256 agreeing) = _aggregate(subjectId, toState, state.lastTransitionAt, policy);
        uint256 participants = evidenceIds.length;

        bytes32 evidenceRoot = keccak256(abi.encode(evidenceIds));
        uint64 subjectVersion = state.version;
        proposalId = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                subjectId,
                subject.policyId,
                subjectVersion,
                fromState,
                toState,
                evidenceRoot
            )
        );
        if (_proposals[proposalId].status != ProposalStatus.None) revert ProposalAlreadyExists(proposalId);

        if (policy.verifier != address(0)) {
            _callVerifier(policy.verifier, proposalId, subjectId, fromState, toState, evidenceIds);
        }

        uint64 nowTs = _now();
        uint64 challengeDeadline = nowTs + policy.challengePeriod;
        uint64 expiresAt = challengeDeadline + _finalizeGrace(policy.evidenceTTL);
        _proposals[proposalId] = Proposal({
            subjectId: subjectId,
            policyId: subject.policyId,
            fromState: fromState,
            toState: toState,
            evidenceRoot: evidenceRoot,
            subjectVersion: subjectVersion,
            proposedAt: nowTs,
            challengeDeadline: challengeDeadline,
            expiresAt: expiresAt,
            proposer: msg.sender,
            challengedAt: 0,
            status: ProposalStatus.Pending,
            // forge-lint: disable-next-line(unsafe-typecast)
            participants: uint8(participants), // <= MAX_SOURCES_PER_SUBJECT (16)
            // forge-lint: disable-next-line(unsafe-typecast)
            agreeing: uint8(agreeing) // <= participants
        });

        _emitProposed(proposalId, subjectId, _proposals[proposalId], evidenceIds);
    }

    // ------------------------------------------------------------- challenge

    /// @notice Challenges a pending proposal. Allowed only before the effective challenge deadline
    ///         (`proposedAt + challengePeriod + pausedDuration`, pausing the clock while Challenged),
    ///         only by a subject stakeholder (the subject creator or the signer of an active source
    ///         of the subject), and once per stakeholder per proposal. The policy resolver may never
    ///         challenge, even if it is also a stakeholder: accuser and judge must differ.
    function challenge(bytes32 proposalId, bytes32 reasonHash) external {
        if (reasonHash == bytes32(0)) revert InvalidReasonHash();
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.status != ProposalStatus.Pending) revert InvalidProposalStatus(proposalId, proposal.status);
        IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
        uint64 effectiveDeadline = proposal.proposedAt + policy.challengePeriod + _pausedDuration[proposalId];
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= effectiveDeadline) revert ChallengeWindowClosed(effectiveDeadline);

        bytes32 subjectId = proposal.subjectId;
        if (
            msg.sender == policy.resolver
                || (msg.sender != registry.getSubject(subjectId).creator
                    && registry.sourceOfSigner(subjectId, msg.sender) == bytes32(0))
        ) revert UnauthorizedChallenger(msg.sender);
        if (_challengers[proposalId][msg.sender]) revert AlreadyChallenged(proposalId);

        uint64 nowTs = _now();
        _challengers[proposalId][msg.sender] = true;
        proposal.status = ProposalStatus.Challenged;
        proposal.challengedAt = nowTs;
        emit TransitionChallenged(proposalId, subjectId, msg.sender, reasonHash, nowTs + policy.resolutionTimeout);
    }

    /// @notice Resolver upholds the challenge: the proposal is Rejected (terminal).
    function upholdChallenge(bytes32 proposalId) external {
        (Proposal storage proposal,) = _resolvable(proposalId);
        proposal.status = ProposalStatus.Rejected;
        emit ChallengeResolved(
            proposalId, proposal.subjectId, msg.sender, true, proposal.challengeDeadline, proposal.expiresAt
        );
    }

    /// @notice Resolver dismisses the challenge: the proposal returns to Pending and the time spent
    ///         in `Challenged` status is added to `_pausedDuration`, shifting `challengeDeadline`
    ///         forward to `max(proposedAt + challengePeriod + pausedDuration, now)` and
    ///         `expiresAt = challengeDeadline + min(evidenceTTL, _MAX_FINALIZE_GRACE)`. Other
    ///         stakeholders that have not challenged yet keep the full remaining challenge window.
    function dismissChallenge(bytes32 proposalId) external {
        (Proposal storage proposal, IArkRegistry.Policy memory policy) = _resolvable(proposalId);
        uint64 nowTs = _now();
        uint64 paused = _pausedDuration[proposalId] + (nowTs - proposal.challengedAt);
        _pausedDuration[proposalId] = paused;
        uint64 challengeDeadline = proposal.proposedAt + policy.challengePeriod + paused;
        // forge-lint: disable-next-line(block-timestamp)
        if (nowTs > challengeDeadline) challengeDeadline = nowTs;
        uint64 expiresAt = challengeDeadline + _finalizeGrace(policy.evidenceTTL);
        proposal.status = ProposalStatus.Pending;
        proposal.challengeDeadline = challengeDeadline;
        proposal.expiresAt = expiresAt;
        emit ChallengeResolved(proposalId, proposal.subjectId, msg.sender, false, challengeDeadline, expiresAt);
    }

    // -------------------------------------------------------------- finalize

    /// @notice Finalizes a pending proposal once its challenge window has passed. Re-applies the
    ///         aggregation rule to the evidence on record now and reverts with the same threshold
    ///         errors as `proposeTransition` if it no longer passes. If the evidence set changed
    ///         since the proposal, the policy verifier is called again on the current set.
    function finalize(bytes32 proposalId) external {
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.status != ProposalStatus.Pending) revert InvalidProposalStatus(proposalId, proposal.status);
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < proposal.challengeDeadline) revert ChallengeWindowActive(proposal.challengeDeadline);
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > proposal.expiresAt) revert FinalizationWindowElapsed(proposal.expiresAt);

        bytes32 subjectId = proposal.subjectId;
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.active) revert SubjectNotActive(subjectId);
        StateRecord storage state = _states[subjectId];
        if (_isSuperseded(proposal, state, subject.policyId)) revert StaleProposal(proposalId);

        bytes32 fromState = proposal.fromState;
        bytes32 toState = proposal.toState;
        IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
        (bytes32[] memory evidenceIds, uint256 agreeing) = _aggregate(subjectId, toState, state.lastTransitionAt, policy);
        bytes32 evidenceRoot = keccak256(abi.encode(evidenceIds));
        if (policy.verifier != address(0) && evidenceRoot != proposal.evidenceRoot) {
            _callVerifier(policy.verifier, proposalId, subjectId, fromState, toState, evidenceIds);
        }

        uint64 nowTs = _now();
        uint64 newVersion = state.version + 1;
        state.currentState = toState;
        state.version = newVersion;
        state.lastTransitionAt = nowTs;
        state.lastTransitionId = proposalId;
        proposal.status = ProposalStatus.Finalized;

        emit StateTransitioned(
            subjectId,
            proposalId,
            msg.sender,
            fromState,
            toState,
            newVersion,
            evidenceRoot,
            evidenceIds,
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(agreeing), // <= participants
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(evidenceIds.length) // <= MAX_SOURCES_PER_SUBJECT (16)
        );
    }

    // ---------------------------------------------------------------- expire

    /// @notice Closes a proposal that can no longer finalize. Permissionless.
    function expireProposal(bytes32 proposalId) external {
        Proposal storage proposal = _proposals[proposalId];
        ProposalStatus status = proposal.status;
        if (status != ProposalStatus.Pending && status != ProposalStatus.Challenged) {
            revert InvalidProposalStatus(proposalId, status);
        }

        bytes32 subjectId = proposal.subjectId;
        ExpiryReason reason;
        if (_isSuperseded(proposal, _states[subjectId], registry.getSubject(subjectId).policyId)) {
            reason = ExpiryReason.Superseded;
        } else if (status == ProposalStatus.Pending) {
            // forge-lint: disable-next-line(block-timestamp)
            if (block.timestamp <= proposal.expiresAt) {
                // forge-lint: disable-next-line(block-timestamp)
                if (block.timestamp < proposal.challengeDeadline) revert ProposalNotExpirable(proposalId);
                IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
                if (_passesAggregation(subjectId, proposal.toState, _states[subjectId].lastTransitionAt, policy)) {
                    revert ProposalNotExpirable(proposalId);
                }
            }
            reason = ExpiryReason.FinalizationWindowElapsed;
        } else {
            uint256 resolveBy = proposal.challengedAt + registry.getPolicy(proposal.policyId).resolutionTimeout;
            // forge-lint: disable-next-line(block-timestamp)
            if (block.timestamp <= resolveBy) revert ProposalNotExpirable(proposalId);
            reason = ExpiryReason.ResolverTimeout;
        }

        proposal.status = ProposalStatus.Expired;
        emit ProposalExpired(proposalId, subjectId, reason);
    }

    // ------------------------------------------------------------------ views

    function getState(bytes32 subjectId) external view returns (StateRecord memory state) {
        state = _states[subjectId];
        if (!state.initialized) {
            IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
            if (!subject.exists) revert SubjectNotFound(subjectId);
            state.currentState = registry.initialState(subject.schemaId);
        }
    }

    function getProposal(bytes32 proposalId) external view returns (Proposal memory) {
        return _proposals[proposalId];
    }

    // --------------------------------------------------------------- internal

    function _initialize(bytes32 subjectId, bytes32 schemaId) private {
        StateRecord storage state = _states[subjectId];
        if (state.initialized) return;
        bytes32 initial = registry.initialState(schemaId);
        state.currentState = initial;
        state.initialized = true;
        emit StateInitialized(subjectId, initial);
    }

    /// @dev Collects the eligible evidence and enforces every policy threshold. Shared by propose
    ///      and finalize so both apply exactly the same rule.
    function _aggregate(bytes32 subjectId, bytes32 toState, uint64 lastTransitionAt, IArkRegistry.Policy memory policy)
        private
        view
        returns (bytes32[] memory ids, uint256 agreeing)
    {
        uint256 activeSources;
        (ids, agreeing, activeSources) = _collectEvidence(subjectId, toState, lastTransitionAt, policy.evidenceTTL);
        uint256 participants = ids.length;
        if (participants < policy.minParticipants) {
            revert InsufficientParticipation(participants, policy.minParticipants);
        }
        if (participants * 10_000 < activeSources * policy.minParticipationBps) {
            revert InsufficientParticipationShare(participants, activeSources, policy.minParticipationBps);
        }
        if (agreeing < policy.minAgreeing) revert InsufficientQuorum(agreeing, policy.minAgreeing);
        if (agreeing * 10_000 < participants * policy.minAgreementBps) {
            revert InsufficientAgreement(agreeing, participants, policy.minAgreementBps);
        }
    }

    /// @dev Non-reverting counterpart of `_aggregate`, used by `expireProposal` to detect proposals
    ///      whose finalize-time re-aggregation currently fails.
    function _passesAggregation(
        bytes32 subjectId,
        bytes32 toState,
        uint64 lastTransitionAt,
        IArkRegistry.Policy memory policy
    ) private view returns (bool) {
        (bytes32[] memory ids, uint256 agreeing, uint256 activeSources) =
            _collectEvidence(subjectId, toState, lastTransitionAt, policy.evidenceTTL);
        uint256 participants = ids.length;
        return participants >= policy.minParticipants
            && participants * 10_000 >= activeSources * policy.minParticipationBps
            && agreeing >= policy.minAgreeing
            && agreeing * 10_000 >= participants * policy.minAgreementBps;
    }

    /// @dev Common checks of uphold/dismiss. Returns the challenged proposal and its policy.
    function _resolvable(bytes32 proposalId)
        private
        view
        returns (Proposal storage proposal, IArkRegistry.Policy memory policy)
    {
        proposal = _proposals[proposalId];
        if (proposal.status != ProposalStatus.Challenged) revert InvalidProposalStatus(proposalId, proposal.status);
        policy = registry.getPolicy(proposal.policyId);
        if (msg.sender != policy.resolver) revert UnauthorizedResolver(msg.sender);
        uint64 resolveBy = proposal.challengedAt + policy.resolutionTimeout;
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > resolveBy) revert ResolutionWindowClosed(resolveBy);
    }

    function _finalizeGrace(uint32 evidenceTTL) private pure returns (uint32) {
        return evidenceTTL < _MAX_FINALIZE_GRACE ? evidenceTTL : _MAX_FINALIZE_GRACE;
    }

    /// @dev Reads the latest evidence of every active source and keeps the eligible ones. Also
    ///      returns the number of active sources (the denominator of `minParticipationBps`).
    ///      Bounded by MAX_SOURCES_PER_SUBJECT.
    function _collectEvidence(bytes32 subjectId, bytes32 toState, uint64 lastTransitionAt, uint256 ttl)
        private
        view
        returns (bytes32[] memory ids, uint256 agreeing, uint256 activeSources)
    {
        IArkRegistry.SourceInfo[] memory sources = registry.getSubjectSources(subjectId);
        uint256 sourceCount = sources.length;
        ids = new bytes32[](sourceCount);
        address[] memory signers = new address[](sourceCount);
        uint256 count = 0;

        for (uint256 i; i < sourceCount; ++i) {
            IArkRegistry.SourceInfo memory source = sources[i];
            if (!source.active) continue;
            ++activeSources;
            // Bounded by MAX_SOURCES_PER_SUBJECT; the evidence module is a trusted immutable module.
            (
                bytes32 evidenceId,
                IArkEvidence.EvidenceRecord memory item
                // forge-lint: disable-next-line(calls-loop)
            ) = evidence.getLatestEvidence(subjectId, source.sourceId);
            if (!item.exists || item.signer != source.signer) continue;
            if (item.observedAt <= lastTransitionAt || item.observedAt <= source.activeSince) continue;
            // forge-lint: disable-next-line(block-timestamp)
            if (item.validUntil < block.timestamp || item.validUntil - item.observedAt > ttl) continue;
            // The registry binds a signer to at most one active source; re-check defensively.
            bool duplicateSigner = false;
            for (uint256 j; j < count; ++j) {
                if (signers[j] == item.signer) {
                    duplicateSigner = true;
                    break;
                }
            }
            if (duplicateSigner) continue;

            signers[count] = item.signer;
            ids[count] = evidenceId;
            ++count;
            if (item.outcome == toState) ++agreeing;
        }

        assembly ("memory-safe") {
            mstore(ids, count)
        }
    }

    function _isSuperseded(Proposal storage proposal, StateRecord storage state, bytes32 currentPolicyId)
        private
        view
        returns (bool)
    {
        return state.version != proposal.subjectVersion || state.currentState != proposal.fromState
            || currentPolicyId != proposal.policyId;
    }

    /// @dev Bounded staticcall: fixed gas, at most 32 bytes of returndata copied, fails closed.
    ///      Reverts with InsufficientGasForVerifier if the caller did not supply enough gas for the
    ///      verifier to receive its full budget (prevents 63/64-rule starvation).
    function _callVerifier(
        address verifier,
        bytes32 proposalId,
        bytes32 subjectId,
        bytes32 fromState,
        bytes32 toState,
        bytes32[] memory evidenceIds
    ) private view {
        bytes memory data = abi.encodeCall(
            IArkVerifier.verify, (proposalId, subjectId, fromState, toState, evidenceIds)
        );
        // EXTCODESIZE warms the verifier account, so the cold-access surcharge (repriced on some
        // chains, e.g. Monad) is paid here and not taken out of the verifier's budget below.
        if (verifier.code.length == 0) revert VerifierRejected(verifier);
        uint256 required = (VERIFIER_GAS_LIMIT * 64) / 63 + _VERIFIER_GAS_RESERVE;
        uint256 available = gasleft();
        if (available < required) revert InsufficientGasForVerifier(available, required);

        bool success;
        uint256 returnSize;
        uint256 result;
        assembly ("memory-safe") {
            let out := mload(0x40)
            success := staticcall(VERIFIER_GAS_LIMIT, verifier, add(data, 0x20), mload(data), out, 0x20)
            returnSize := returndatasize()
            result := mload(out)
        }
        if (!success || returnSize != 32 || result != 1) revert VerifierRejected(verifier);
    }

    function _emitProposed(bytes32 proposalId, bytes32 subjectId, Proposal storage p, bytes32[] memory evidenceIds)
        private
    {
        emit TransitionProposed(
            proposalId,
            subjectId,
            p.proposer,
            p.policyId,
            p.subjectVersion,
            p.fromState,
            p.toState,
            p.evidenceRoot,
            evidenceIds,
            p.agreeing,
            p.participants,
            p.challengeDeadline,
            p.expiresAt
        );
    }

    function _now() private view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(block.timestamp); // timestamps fit in uint64 for ~5.8e11 years
    }
}
