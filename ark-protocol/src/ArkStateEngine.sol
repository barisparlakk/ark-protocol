// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IArkRegistry} from "./interfaces/IArkRegistry.sol";
import {IArkEvidence} from "./interfaces/IArkEvidence.sol";
import {IArkVerifier} from "./interfaces/IArkVerifier.sol";

/// @notice Policy-driven state transitions with a challenge window.
contract ArkStateEngine {
    enum ProposalStatus { None, Pending, Challenged, Finalized, Rejected }

    struct StateRecord {
        bytes32 currentState;
        uint64 version;
        uint64 updatedAt;
        bytes32 lastTransitionId;
        bool initialized;
    }

    struct Proposal {
        bytes32 subjectId;
        bytes32 fromState;
        bytes32 toState;
        bytes32 evidenceRoot;
        bytes32 policyId;
        uint64 subjectVersion;
        uint64 proposedAt;
        uint64 challengeDeadline;
        ProposalStatus status;
        bytes32 challengeReasonHash;
    }

    IArkRegistry public immutable registry;
    IArkEvidence public immutable evidence;

    mapping(bytes32 => StateRecord) private states;
    mapping(bytes32 => Proposal) public proposals;
    mapping(bytes32 => uint256) public subjectProposalNonce;

    event StateInitialized(bytes32 indexed subjectId, bytes32 initialState);
    event TransitionProposed(
        bytes32 indexed proposalId,
        bytes32 indexed subjectId,
        bytes32 fromState,
        bytes32 toState,
        bytes32 evidenceRoot,
        uint64 challengeDeadline
    );
    event TransitionChallenged(bytes32 indexed proposalId, address indexed challenger, bytes32 reasonHash);
    event DisputeResolved(bytes32 indexed proposalId, bool upheld);
    event StateTransitioned(
        bytes32 indexed subjectId,
        bytes32 indexed transitionId,
        bytes32 previousState,
        bytes32 newState,
        uint64 version
    );

    error InvalidSubject();
    error InvalidTransition();
    error InvalidEvidence();
    error InsufficientQuorum();
    error UnauthorizedResolver();
    error InvalidProposal();
    error ChallengeWindowActive();
    error ChallengeWindowClosed();
    error UnresolvedDispute();
    error StaleSubjectVersion();

    constructor(address registry_, address evidence_) {
        if (registry_ == address(0) || evidence_ == address(0)) revert InvalidSubject();
        registry = IArkRegistry(registry_);
        evidence = IArkEvidence(evidence_);
    }

    function initializeSubject(bytes32 subjectId) public {
        if (states[subjectId].initialized) return;
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.exists || !subject.active) revert InvalidSubject();
        bytes32 initial = registry.initialState(subject.schemaId);
        states[subjectId] = StateRecord(initial, 0, uint64(block.timestamp), bytes32(0), true);
        emit StateInitialized(subjectId, initial);
    }

    function getState(bytes32 subjectId) external view returns (StateRecord memory state) {
        state = states[subjectId];
        if (!state.initialized) {
            IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
            if (!subject.exists) revert InvalidSubject();
            state.currentState = registry.initialState(subject.schemaId);
        }
    }

    function proposeTransition(
        bytes32 subjectId,
        bytes32 toState,
        bytes32[] calldata evidenceIds
    ) external returns (bytes32 proposalId) {
        initializeSubject(subjectId);
        IArkRegistry.Subject memory subject = registry.getSubject(subjectId);
        if (!subject.active) revert InvalidSubject();

        IArkRegistry.Policy memory policy = registry.getPolicy(subject.policyId);
        StateRecord storage state = states[subjectId];
        if (!registry.isValidState(subject.schemaId, toState) || toState == state.currentState) {
            revert InvalidTransition();
        }
        if (evidenceIds.length < policy.minEvidence || evidenceIds.length > 32) revert InsufficientQuorum();

        uint256 matching;
        bytes32[] memory sourceIds = new bytes32[](evidenceIds.length);
        bytes32[] memory validEvidenceIds = new bytes32[](evidenceIds.length);

        for (uint256 i; i < evidenceIds.length; ++i) {
            IArkEvidence.EvidenceRecord memory item = evidence.getEvidence(evidenceIds[i]);
            if (!item.exists || item.subjectId != subjectId || item.validUntil < block.timestamp) {
                revert InvalidEvidence();
            }
            for (uint256 j; j < i; ++j) {
                if (evidenceIds[j] == evidenceIds[i] || sourceIds[j] == item.sourceId) revert InvalidEvidence();
            }
            sourceIds[i] = item.sourceId;
            validEvidenceIds[i] = evidenceIds[i];
            if (item.outcome == toState) ++matching;
        }

        if (matching < policy.minEvidence || matching * 10_000 < evidenceIds.length * policy.minAgreementBps) {
            revert InsufficientQuorum();
        }
        if (matching < policy.minSources) revert InsufficientQuorum();

        bytes32 evidenceRoot = keccak256(abi.encode(validEvidenceIds));
        uint256 nonce = subjectProposalNonce[subjectId]++;
        proposalId = keccak256(abi.encode(
            block.chainid, address(this), subjectId, state.version, state.currentState, toState, evidenceRoot, nonce
        ));

        if (policy.verifier != address(0)) {
            (bool ok, bytes memory result) = policy.verifier.staticcall{gas: 150_000}(
                abi.encodeCall(IArkVerifier.verify, (subjectId, proposalId, evidenceRoot))
            );
            if (!ok || result.length < 32 || !abi.decode(result, (bool))) revert InvalidEvidence();
        }

        uint64 deadline = uint64(block.timestamp + policy.challengePeriod);
        proposals[proposalId] = Proposal({
            subjectId: subjectId,
            fromState: state.currentState,
            toState: toState,
            evidenceRoot: evidenceRoot,
            policyId: subject.policyId,
            subjectVersion: state.version,
            proposedAt: uint64(block.timestamp),
            challengeDeadline: deadline,
            status: ProposalStatus.Pending,
            challengeReasonHash: bytes32(0)
        });

        emit TransitionProposed(proposalId, subjectId, state.currentState, toState, evidenceRoot, deadline);
    }

    function challenge(bytes32 proposalId, bytes32 reasonHash) external {
        Proposal storage proposal = proposals[proposalId];
        if (proposal.status != ProposalStatus.Pending || reasonHash == bytes32(0)) revert InvalidProposal();
        if (block.timestamp >= proposal.challengeDeadline) revert ChallengeWindowClosed();

        proposal.status = ProposalStatus.Challenged;
        proposal.challengeReasonHash = reasonHash;
        emit TransitionChallenged(proposalId, msg.sender, reasonHash);
    }

    function resolveDispute(bytes32 proposalId, bool upheld) external {
        Proposal storage proposal = proposals[proposalId];
        if (proposal.status != ProposalStatus.Challenged) revert InvalidProposal();
        IArkRegistry.Policy memory policy = registry.getPolicy(proposal.policyId);
        if (msg.sender != policy.resolver) revert UnauthorizedResolver();

        if (upheld) {
            proposal.status = ProposalStatus.Pending;
            proposal.challengeDeadline = uint64(block.timestamp + policy.challengePeriod);
        } else {
            proposal.status = ProposalStatus.Rejected;
        }
        emit DisputeResolved(proposalId, upheld);
    }

    function finalize(bytes32 proposalId) external {
        Proposal storage proposal = proposals[proposalId];
        if (proposal.status != ProposalStatus.Pending) revert InvalidProposal();
        if (block.timestamp < proposal.challengeDeadline) revert ChallengeWindowActive();

        StateRecord storage state = states[proposal.subjectId];
        if (state.version != proposal.subjectVersion || state.currentState != proposal.fromState) {
            revert StaleSubjectVersion();
        }

        state.currentState = proposal.toState;
        state.version += 1;
        state.updatedAt = uint64(block.timestamp);
        state.lastTransitionId = proposalId;
        proposal.status = ProposalStatus.Finalized;

        emit StateTransitioned(
            proposal.subjectId, proposalId, proposal.fromState, proposal.toState, state.version
        );
    }
}
