// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "./interfaces/IArkStateEngine.sol";
import {IArkVerifier} from "./interfaces/IArkVerifier.sol";

/// @title ArkStateEngine
/// @notice Evidence -> Policy -> State Transition, with a single-challenge window and a
///         resolver timeout.
/// @dev Aggregation rule (no proposer choice of evidence):
///      For every active source of the subject, the engine reads that source's latest evidence and
///      counts it if it is (a) signed by the source's current signer, (b) observed strictly after
///      both the last finalized transition and the source's `activeSince`, (c) still valid
///      (`validUntil >= now`) and (d) within the current policy TTL. Counted evidence is the
///      participant set; evidence whose outcome equals the target state is the agreeing set.
///      A proposal needs participants >= minParticipants, agreeing >= minAgreeing and
///      agreeing * 10_000 >= participants * minAgreementBps (bps > 5000, so at most one target
///      state can pass at a time). The loop is bounded by MAX_SOURCES_PER_SUBJECT (16).
///
///      Lifecycle: Pending --(challenge, once, before challengeDeadline)--> Challenged
///      Challenged --(resolver, before challengedAt + resolutionTimeout)--> Rejected | Pending
///      Challenged --(anyone, after resolutionTimeout)--> Expired(ResolverTimeout)
///      Pending --(anyone, challengeDeadline <= now <= expiresAt)--> Finalized
///      Pending --(anyone, now > expiresAt)--> Expired(FinalizationWindowElapsed)
///      Pending|Challenged --(anyone, version or policy moved)--> Expired(Superseded)
contract ArkStateEngine is IArkStateEngine {
    /// @notice Gas forwarded to an external verifier.
    uint256 public constant VERIFIER_GAS_LIMIT = 150_000;
    /// @dev Gas kept back after the verifier call for bookkeeping. With the 63/64 rule the caller
    ///      must hold at least `VERIFIER_GAS_LIMIT * 64 / 63 + reserve` before the call.
    uint256 private constant _VERIFIER_GAS_RESERVE = 10_000;

    IArkRegistry public immutable registry;
    IArkEvidence public immutable evidence;

    mapping(bytes32 subjectId => StateRecord) private _states;
    mapping(bytes32 proposalId => Proposal) private _proposals;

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
        (bytes32[] memory evidenceIds, uint256 agreeing) =
            _collectEvidence(subjectId, toState, state.lastTransitionAt, policy.evidenceTTL);
        uint256 participants = evidenceIds.length;

        if (participants < policy.minParticipants) {
            revert InsufficientParticipation(participants, policy.minParticipants);
        }
        if (agreeing < policy.minAgreeing) revert InsufficientQuorum(agreeing, policy.minAgreeing);
        if (agreeing * 10_000 < participants * policy.minAgreementBps) {
            revert InsufficientAgreement(agreeing, participants, policy.minAgreementBps);
        }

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
        uint64 expiresAt = challengeDeadline + policy.evidenceTTL;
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

    /// @notice Challenges a pending proposal. One challenge per proposal, only before the
    ///         challenge deadline, only by a subject stakeholder: the subject creator, the policy
    ///         resolver, or the signer of an active source of the subject.
    function challenge(bytes32 proposalId, bytes32 reasonHash) external {
        if (reasonHash == bytes32(0)) revert InvalidReasonHash();
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.status != ProposalStatus.Pending) revert InvalidProposalStatus(proposalId, proposal.status);
        if (proposal.challengedAt != 0) revert AlreadyChallenged(proposalId);
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= proposal.challengeDeadline) revert ChallengeWindowClosed(proposal.challengeDeadline);

        bytes32 subjectId = proposal.subjectId;
        IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
        if (
            msg.sender != policy.resolver && msg.sender != registry.getSubject(subjectId).creator
                && registry.sourceOfSigner(subjectId, msg.sender) == bytes32(0)
        ) revert UnauthorizedChallenger(msg.sender);

        uint64 nowTs = _now();
        proposal.status = ProposalStatus.Challenged;
        proposal.challengedAt = nowTs;
        emit TransitionChallenged(proposalId, subjectId, msg.sender, reasonHash, nowTs + policy.resolutionTimeout);
    }

    /// @notice Resolver decision on a challenged proposal.
    /// @param challengeUpheld true: the challenge is valid and the proposal is Rejected.
    ///        false: the challenge is dismissed; the proposal returns to Pending and can be
    ///        finalized immediately (it cannot be challenged again).
    function resolveChallenge(bytes32 proposalId, bool challengeUpheld) external {
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.status != ProposalStatus.Challenged) revert InvalidProposalStatus(proposalId, proposal.status);
        IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
        if (msg.sender != policy.resolver) revert UnauthorizedResolver(msg.sender);
        uint64 resolveBy = proposal.challengedAt + policy.resolutionTimeout;
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > resolveBy) revert ResolutionWindowClosed(resolveBy);

        if (challengeUpheld) {
            proposal.status = ProposalStatus.Rejected;
        } else {
            uint64 nowTs = _now();
            proposal.status = ProposalStatus.Pending;
            proposal.challengeDeadline = nowTs;
            proposal.expiresAt = nowTs + policy.evidenceTTL;
        }
        emit ChallengeResolved(
            proposalId, proposal.subjectId, msg.sender, challengeUpheld, proposal.challengeDeadline, proposal.expiresAt
        );
    }

    // -------------------------------------------------------------- finalize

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

        uint64 nowTs = _now();
        uint64 newVersion = state.version + 1;
        state.currentState = proposal.toState;
        state.version = newVersion;
        state.lastTransitionAt = nowTs;
        state.lastTransitionId = proposalId;
        proposal.status = ProposalStatus.Finalized;

        emit StateTransitioned(subjectId, proposalId, msg.sender, proposal.fromState, proposal.toState, newVersion);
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
            if (block.timestamp <= proposal.expiresAt) revert ProposalNotExpirable(proposalId);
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

    /// @dev Reads the latest evidence of every active source and keeps the eligible ones.
    ///      Bounded by MAX_SOURCES_PER_SUBJECT.
    function _collectEvidence(bytes32 subjectId, bytes32 toState, uint64 lastTransitionAt, uint256 ttl)
        private
        view
        returns (bytes32[] memory ids, uint256 agreeing)
    {
        IArkRegistry.SourceInfo[] memory sources = registry.getSubjectSources(subjectId);
        uint256 sourceCount = sources.length;
        ids = new bytes32[](sourceCount);
        address[] memory signers = new address[](sourceCount);
        uint256 count = 0;

        for (uint256 i; i < sourceCount; ++i) {
            IArkRegistry.SourceInfo memory source = sources[i];
            if (!source.active) continue;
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
