// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IArkRegistry} from "./IArkRegistry.sol";
import {IArkEvidence} from "./IArkEvidence.sol";

/// @title IArkStateEngine
/// @notice External surface of the state engine: Evidence -> Policy -> State Transition with a
///         bounded challenge/resolution flow and an evidence re-check at finalization.
interface IArkStateEngine {
    // ------------------------------------------------------------------ types

    enum ProposalStatus {
        None,
        Pending,
        Challenged,
        Finalized,
        Rejected,
        Expired
    }

    enum ExpiryReason {
        None,
        /// Subject version or policy changed after the proposal was created.
        Superseded,
        /// The proposal was not finalized before `expiresAt`, or its finalize-time evidence
        /// re-aggregation failed at or after `challengeDeadline`.
        FinalizationWindowElapsed,
        /// The resolver did not resolve the challenge before `challengedAt + resolutionTimeout`.
        ResolverTimeout
    }

    /// @notice Finalized state of a subject.
    /// @param lastTransitionAt Timestamp of the last finalized transition, 0 if none. Only evidence
    ///        observed strictly after it can drive the next transition.
    struct StateRecord {
        bytes32 currentState;
        uint64 version;
        uint64 lastTransitionAt;
        bool initialized;
        bytes32 lastTransitionId;
    }

    /// @notice A transition proposal. Records the propose-time evidence snapshot; the set actually
    ///         used at finalization is reported in `StateTransitioned`.
    /// @param proposedAt Proposal creation timestamp. The challenge clock pauses while `Challenged`;
    ///        challenges are accepted while `now < proposedAt + policy.challengePeriod + pausedDuration`
    ///        (equal to `challengeDeadline` once Pending).
    /// @param challengeDeadline Finalize allowed from this time. Starts at `proposedAt + challengePeriod`;
    ///        each dismissal adds `now - challengedAt` to `pausedDuration` and sets
    ///        `challengeDeadline = max(proposedAt + challengePeriod + pausedDuration, now)`.
    /// @param expiresAt Finalize allowed while `now <= expiresAt`; afterwards the proposal can only
    ///        expire. Equals `challengeDeadline + min(evidenceTTL, 1 hours)`.
    /// @param challengedAt Timestamp of the latest challenge, 0 if never challenged.
    /// @param participants Propose-time participant count.
    /// @param agreeing Propose-time agreeing count.
    struct Proposal {
        bytes32 subjectId;
        bytes32 policyId;
        bytes32 fromState;
        bytes32 toState;
        bytes32 evidenceRoot;
        uint64 subjectVersion;
        uint64 proposedAt;
        uint64 challengeDeadline;
        uint64 expiresAt;
        address proposer;
        uint64 challengedAt;
        ProposalStatus status;
        uint8 participants;
        uint8 agreeing;
    }

    // ----------------------------------------------------------------- events

    event StateInitialized(bytes32 indexed subjectId, bytes32 initialState);
    /// @dev `evidenceIds` lists every counted evidence (agreeing and dissenting), in source
    ///      registration order. `evidenceRoot = keccak256(abi.encode(evidenceIds))`.
    event TransitionProposed(
        bytes32 indexed proposalId,
        bytes32 indexed subjectId,
        address indexed proposer,
        bytes32 policyId,
        uint64 subjectVersion,
        bytes32 fromState,
        bytes32 toState,
        bytes32 evidenceRoot,
        bytes32[] evidenceIds,
        uint8 agreeing,
        uint8 participants,
        uint64 challengeDeadline,
        uint64 expiresAt
    );
    event TransitionChallenged(
        bytes32 indexed proposalId,
        bytes32 indexed subjectId,
        address indexed challenger,
        bytes32 reasonHash,
        uint64 resolveBy
    );
    /// @dev Emitted by `upholdChallenge` (`challengeUpheld == true`, proposal Rejected) and by
    ///      `dismissChallenge` (`challengeUpheld == false`, proposal back to Pending, finalizable from
    ///      `challengeDeadline` until `expiresAt`). Deadlines are the post-resolution values.
    event ChallengeResolved(
        bytes32 indexed proposalId,
        bytes32 indexed subjectId,
        address indexed resolver,
        bool challengeUpheld,
        uint64 challengeDeadline,
        uint64 expiresAt
    );
    event ProposalExpired(bytes32 indexed proposalId, bytes32 indexed subjectId, ExpiryReason reason);
    /// @dev `evidenceIds`, `agreeing` and `participants` are the finalize-time set that passed the
    ///      policy, in source registration order; `evidenceRoot = keccak256(abi.encode(evidenceIds))`.
    ///      It can differ from the proposal's set when sources reported again during the window.
    event StateTransitioned(
        bytes32 indexed subjectId,
        bytes32 indexed proposalId,
        address indexed finalizer,
        bytes32 previousState,
        bytes32 newState,
        uint64 version,
        bytes32 evidenceRoot,
        bytes32[] evidenceIds,
        uint8 agreeing,
        uint8 participants
    );

    // ----------------------------------------------------------------- errors

    error InvalidModule();
    error SubjectNotFound(bytes32 subjectId);
    error SubjectNotActive(bytes32 subjectId);
    error InvalidTargetState(bytes32 toState);
    error InsufficientParticipation(uint256 participants, uint256 required);
    error InsufficientParticipationShare(uint256 participants, uint256 activeSources, uint16 minParticipationBps);
    error InsufficientQuorum(uint256 agreeing, uint256 required);
    error InsufficientAgreement(uint256 agreeing, uint256 participants, uint256 requiredBps);
    error ProposalAlreadyExists(bytes32 proposalId);
    error InsufficientGasForVerifier(uint256 available, uint256 required);
    error VerifierRejected(address verifier);
    error InvalidProposalStatus(bytes32 proposalId, ProposalStatus status);
    error InvalidReasonHash();
    error UnauthorizedChallenger(address caller);
    error AlreadyChallenged(bytes32 proposalId);
    error ChallengeWindowClosed(uint64 challengeDeadline);
    error UnauthorizedResolver(address caller);
    error ResolutionWindowClosed(uint64 resolveBy);
    error ChallengeWindowActive(uint64 challengeDeadline);
    error FinalizationWindowElapsed(uint64 expiresAt);
    error StaleProposal(bytes32 proposalId);
    error ProposalNotExpirable(bytes32 proposalId);

    // -------------------------------------------------------------- functions

    function VERIFIER_GAS_LIMIT() external view returns (uint256);
    function registry() external view returns (IArkRegistry);
    function evidence() external view returns (IArkEvidence);

    function initializeSubject(bytes32 subjectId) external;
    function proposeTransition(bytes32 subjectId, bytes32 toState) external returns (bytes32 proposalId);
    function challenge(bytes32 proposalId, bytes32 reasonHash) external;
    function upholdChallenge(bytes32 proposalId) external;
    function dismissChallenge(bytes32 proposalId) external;
    function finalize(bytes32 proposalId) external;
    function expireProposal(bytes32 proposalId) external;

    /// @notice Finalized state of a subject. For an existing but uninitialized subject this returns
    ///         the schema's initial state with version 0 and `initialized == false`.
    function getState(bytes32 subjectId) external view returns (StateRecord memory);
    function getProposal(bytes32 proposalId) external view returns (Proposal memory);
}
