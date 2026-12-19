// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "../core/ArkTestBase.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

/// @notice Stateless fuzz tests for ArkStateEngine threshold maths (participants, agreeing,
///         agreementBps, participationBps) against an independent reference model, at both
///         proposeTransition and finalize re-check.
contract ArkStateEngineFuzzTest is ArkTestBase {
    enum ThresholdVerdict {
        Pass,
        InsufficientParticipation,
        InsufficientParticipationShare,
        InsufficientQuorum,
        InsufficientAgreement
    }

    /// @dev Independent reference model of the normative aggregation rule in docs/interfaces.md.
    function _referenceEvaluate(
        uint256 activeSources,
        uint256 participants,
        uint256 agreeing,
        uint16 minParticipants,
        uint16 minParticipationBps,
        uint16 minAgreeing,
        uint16 minAgreementBps
    ) private pure returns (ThresholdVerdict) {
        if (participants < minParticipants) {
            return ThresholdVerdict.InsufficientParticipation;
        }
        if (minParticipationBps != 0 && participants * 10_000 < activeSources * minParticipationBps) {
            return ThresholdVerdict.InsufficientParticipationShare;
        }
        if (agreeing < minAgreeing) {
            return ThresholdVerdict.InsufficientQuorum;
        }
        if (agreeing * 10_000 < participants * minAgreementBps) {
            return ThresholdVerdict.InsufficientAgreement;
        }
        return ThresholdVerdict.Pass;
    }

    function _sourceId(uint256 i) private pure returns (bytes32) {
        return keccak256(abi.encode("fuzz-src", i));
    }

    function _sourceKey(uint256 i) private pure returns (uint256) {
        return 0x2000 + i;
    }

    /// @notice Fuzz source counts (active + inactive), participant counts, agreeing counts, and
    ///         all four policy thresholds; assert proposeTransition matches the reference model
    ///         in both accept/reject verdict and exact error selector/arguments.
    function testFuzz_thresholdMaths_proposeMatchesReferenceModel(
        uint8 activeSeed,
        uint8 inactiveSeed,
        uint8 participantsSeed,
        uint8 agreeingSeed,
        uint16 minParticipantsSeed,
        uint16 minAgreeingSeed,
        uint16 minAgreementBpsSeed,
        uint16 minParticipationBpsSeed
    ) public {
        uint256 activeCount = bound(uint256(activeSeed), 1, 16);
        uint256 inactiveCount = bound(uint256(inactiveSeed), 0, 16 - activeCount);
        uint256 participants = bound(uint256(participantsSeed), 0, activeCount);
        uint256 agreeing = bound(uint256(agreeingSeed), 0, participants);

        uint16 minParticipants = uint16(bound(uint256(minParticipantsSeed), 1, 16));
        uint16 minAgreeing = uint16(bound(uint256(minAgreeingSeed), 1, minParticipants));
        uint16 minAgreementBps = uint16(bound(uint256(minAgreementBpsSeed), 5_001, 10_000));
        uint16 minParticipationBps = uint16(bound(uint256(minParticipationBpsSeed), 0, 10_000));

        IArkRegistry.PolicyConfig memory cfg = _config(minParticipants, minAgreeing, minAgreementBps);
        cfg.minParticipationBps = minParticipationBps;

        bytes32 policyId = keccak256("FUZZ-THRESH-POLICY");
        registry.registerPolicy(policyId, cfg);

        vm.startPrank(creator);
        bytes32 sub = registry.createSubject(keccak256("fuzz-thresh-subject"), policyId, keccak256("meta"));
        for (uint256 i; i < activeCount; ++i) {
            registry.configureSource(sub, _sourceId(i), vm.addr(_sourceKey(i)), true);
        }
        // Inactive sources must not enter activeSources denominator or participant count.
        for (uint256 j; j < inactiveCount; ++j) {
            uint256 idx = activeCount + j;
            registry.configureSource(sub, _sourceId(idx), vm.addr(_sourceKey(idx)), false);
        }
        vm.stopPrank();

        // Advance past activeSince so submitted observations are strictly newer.
        _skip(1);

        for (uint256 i; i < participants; ++i) {
            bytes32 outcome = i < agreeing ? OFFLINE : HEALTHY;
            _submitFor(sub, _sourceKey(i), _sourceId(i), outcome);
        }

        ThresholdVerdict expected = _referenceEvaluate(
            activeCount, participants, agreeing, minParticipants, minParticipationBps, minAgreeing, minAgreementBps
        );

        if (expected == ThresholdVerdict.InsufficientParticipation) {
            vm.expectRevert(
                abi.encodeWithSelector(IArkStateEngine.InsufficientParticipation.selector, participants, minParticipants)
            );
            engine.proposeTransition(sub, OFFLINE);
        } else if (expected == ThresholdVerdict.InsufficientParticipationShare) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    IArkStateEngine.InsufficientParticipationShare.selector,
                    participants,
                    activeCount,
                    minParticipationBps
                )
            );
            engine.proposeTransition(sub, OFFLINE);
        } else if (expected == ThresholdVerdict.InsufficientQuorum) {
            vm.expectRevert(
                abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, agreeing, minAgreeing)
            );
            engine.proposeTransition(sub, OFFLINE);
        } else if (expected == ThresholdVerdict.InsufficientAgreement) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    IArkStateEngine.InsufficientAgreement.selector, agreeing, participants, minAgreementBps
                )
            );
            engine.proposeTransition(sub, OFFLINE);
        } else {
            bytes32 pid = engine.proposeTransition(sub, OFFLINE);
            IArkStateEngine.Proposal memory p = engine.getProposal(pid);
            assertEq(uint8(p.status), uint8(IArkStateEngine.ProposalStatus.Pending));
            assertEq(p.participants, participants);
            assertEq(p.agreeing, agreeing);

            // Because minAgreementBps > 5000, the competing outcome (HEALTHY) cannot also pass.
            uint256 dissenting = participants - agreeing;
            ThresholdVerdict alt = _referenceEvaluate(
                activeCount,
                participants,
                dissenting,
                minParticipants,
                minParticipationBps,
                minAgreeing,
                minAgreementBps
            );
            assertTrue(alt != ThresholdVerdict.Pass);
            vm.expectRevert();
            engine.proposeTransition(sub, HEALTHY);
        }
    }

    /// @notice Fuzz finalize-time threshold re-check when sources flip outcomes or are deactivated
    ///         during the challenge window; assert finalize matches the reference model.
    function testFuzz_thresholdMaths_finalizeRecheckMatchesReferenceModel(
        uint8 totalSourcesSeed,
        uint8 flipToDissentSeed,
        uint8 deactivateSeed,
        uint16 minParticipationBpsSeed,
        uint16 minAgreementBpsSeed
    ) public {
        uint256 totalSources = bound(uint256(totalSourcesSeed), 2, 16);
        uint16 minParticipants = uint16(bound(totalSources / 2, 1, totalSources));
        uint16 minAgreeing = uint16(bound(minParticipants, 1, minParticipants));
        uint16 minAgreementBps = uint16(bound(uint256(minAgreementBpsSeed), 5_001, 10_000));
        uint16 minParticipationBps = uint16(bound(uint256(minParticipationBpsSeed), 0, 10_000));

        IArkRegistry.PolicyConfig memory cfg = _config(minParticipants, minAgreeing, minAgreementBps);
        cfg.minParticipationBps = minParticipationBps;
        cfg.evidenceTTL = 240;

        bytes32 policyId = keccak256("FUZZ-FIN-POLICY");
        registry.registerPolicy(policyId, cfg);

        vm.startPrank(creator);
        bytes32 sub = registry.createSubject(keccak256("fuzz-fin-subject"), policyId, keccak256("meta"));
        for (uint256 i; i < totalSources; ++i) {
            registry.configureSource(sub, _sourceId(i), vm.addr(_sourceKey(i)), true);
        }
        vm.stopPrank();

        _skip(1);
        for (uint256 i; i < totalSources; ++i) {
            _submitFor(sub, _sourceKey(i), _sourceId(i), OFFLINE);
        }
        bytes32 pid = engine.proposeTransition(sub, OFFLINE);

        // Mutate evidence and active set during the challenge window.
        uint256 deactivateCount = bound(uint256(deactivateSeed), 0, totalSources);
        uint256 remainingActive = totalSources - deactivateCount;
        uint256 flipCount = bound(uint256(flipToDissentSeed), 0, remainingActive);

        _skip(1);
        vm.startPrank(creator);
        for (uint256 i; i < deactivateCount; ++i) {
            registry.configureSource(sub, _sourceId(i), vm.addr(_sourceKey(i)), false);
        }
        vm.stopPrank();

        for (uint256 j; j < flipCount; ++j) {
            uint256 idx = deactivateCount + j;
            _submitFor(sub, _sourceKey(idx), _sourceId(idx), HEALTHY);
        }

        _warp(engine.getProposal(pid).challengeDeadline);

        uint256 finalActive = remainingActive;
        uint256 finalParticipants = remainingActive;
        uint256 finalAgreeing = remainingActive - flipCount;

        ThresholdVerdict expected = _referenceEvaluate(
            finalActive,
            finalParticipants,
            finalAgreeing,
            minParticipants,
            minParticipationBps,
            minAgreeing,
            minAgreementBps
        );

        if (expected == ThresholdVerdict.Pass) {
            engine.finalize(pid);
            assertEq(engine.getState(sub).currentState, OFFLINE);
            assertEq(engine.getState(sub).version, 1);
            assertEq(uint8(engine.getProposal(pid).status), uint8(IArkStateEngine.ProposalStatus.Finalized));
        } else {
            if (expected == ThresholdVerdict.InsufficientParticipation) {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IArkStateEngine.InsufficientParticipation.selector, finalParticipants, minParticipants
                    )
                );
            } else if (expected == ThresholdVerdict.InsufficientParticipationShare) {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IArkStateEngine.InsufficientParticipationShare.selector,
                        finalParticipants,
                        finalActive,
                        minParticipationBps
                    )
                );
            } else if (expected == ThresholdVerdict.InsufficientQuorum) {
                vm.expectRevert(
                    abi.encodeWithSelector(IArkStateEngine.InsufficientQuorum.selector, finalAgreeing, minAgreeing)
                );
            } else {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IArkStateEngine.InsufficientAgreement.selector,
                        finalAgreeing,
                        finalParticipants,
                        minAgreementBps
                    )
                );
            }
            engine.finalize(pid);
            assertEq(engine.getState(sub).version, 0);
            assertEq(uint8(engine.getProposal(pid).status), uint8(IArkStateEngine.ProposalStatus.Pending));
        }
    }
}
