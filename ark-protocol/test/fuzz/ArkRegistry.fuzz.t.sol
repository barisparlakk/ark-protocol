// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "../core/ArkTestBase.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {ApproveVerifier} from "../mocks/MockVerifiers.sol";

/// @notice Stateless fuzz tests for ArkRegistry policy configuration validation bounds.
contract ArkRegistryFuzzTest is ArkTestBase {
    uint32 private constant _MIN_CHALLENGE_PERIOD = 60;
    uint32 private constant _MAX_DURATION = 30 days;
    uint16 private constant _MAX_SOURCES = 16;

    ApproveVerifier internal validVerifier;

    function setUp() public override {
        super.setUp();
        validVerifier = new ApproveVerifier();
    }

    function _validBaseConfig() private view returns (IArkRegistry.PolicyConfig memory) {
        return IArkRegistry.PolicyConfig({
            schemaId: SCHEMA,
            previousPolicyId: bytes32(0),
            minParticipants: 2,
            minAgreeing: 2,
            minAgreementBps: 6_000,
            minParticipationBps: 5_000,
            evidenceTTL: 120,
            challengePeriod: 60,
            resolutionTimeout: 60,
            verifier: address(0),
            resolver: resolver
        });
    }

    /// @notice Any PolicyConfig inside all documented bounds is accepted and stored verbatim.
    function testFuzz_registerPolicy_validConfigAccepted(
        bytes32 policyId,
        uint16 minParticipantsSeed,
        uint16 minAgreeingSeed,
        uint16 minAgreementBpsSeed,
        uint16 minParticipationBpsSeed,
        uint32 challengePeriodSeed,
        uint32 evidenceTTLSeed,
        uint32 resolutionTimeoutSeed,
        address resolverAddr,
        bool useVerifier
    ) public {
        vm.assume(policyId != bytes32(0) && policyId != POLICY);
        vm.assume(resolverAddr != address(0));

        uint16 minParticipants = uint16(bound(uint256(minParticipantsSeed), 1, _MAX_SOURCES));
        uint16 minAgreeing = uint16(bound(uint256(minAgreeingSeed), 1, minParticipants));
        uint16 minAgreementBps = uint16(bound(uint256(minAgreementBpsSeed), 5_001, 10_000));
        uint16 minParticipationBps = uint16(bound(uint256(minParticipationBpsSeed), 0, 10_000));
        uint32 challengePeriod =
            uint32(bound(uint256(challengePeriodSeed), _MIN_CHALLENGE_PERIOD, _MAX_DURATION));
        uint32 evidenceTTL = uint32(bound(uint256(evidenceTTLSeed), challengePeriod, _MAX_DURATION));
        // Lower bound 60 stays compatible with P3-03 hardening (resolutionTimeout >= 60).
        uint32 resolutionTimeout =
            uint32(bound(uint256(resolutionTimeoutSeed), _MIN_CHALLENGE_PERIOD, _MAX_DURATION));
        address verifierAddr = useVerifier ? address(validVerifier) : address(0);

        IArkRegistry.PolicyConfig memory cfg = IArkRegistry.PolicyConfig({
            schemaId: SCHEMA,
            previousPolicyId: bytes32(0),
            minParticipants: minParticipants,
            minAgreeing: minAgreeing,
            minAgreementBps: minAgreementBps,
            minParticipationBps: minParticipationBps,
            evidenceTTL: evidenceTTL,
            challengePeriod: challengePeriod,
            resolutionTimeout: resolutionTimeout,
            verifier: verifierAddr,
            resolver: resolverAddr
        });

        registry.registerPolicy(policyId, cfg);

        IArkRegistry.Policy memory stored = registry.getPolicy(policyId);
        assertTrue(stored.exists);
        assertEq(stored.schemaId, SCHEMA);
        assertEq(stored.familyId, policyId);
        assertEq(stored.previousPolicyId, bytes32(0));
        assertEq(stored.version, 1);
        assertEq(stored.minParticipants, minParticipants);
        assertEq(stored.minAgreeing, minAgreeing);
        assertEq(stored.minAgreementBps, minAgreementBps);
        assertEq(stored.minParticipationBps, minParticipationBps);
        assertEq(stored.evidenceTTL, evidenceTTL);
        assertEq(stored.challengePeriod, challengePeriod);
        assertEq(stored.resolutionTimeout, resolutionTimeout);
        assertEq(stored.verifier, verifierAddr);
        assertEq(stored.resolver, resolverAddr);
    }

    /// @notice challengePeriod < 60 or > 30 days must revert with InvalidPolicy.
    function testFuzz_registerPolicy_invalidChallengePeriodReverts(uint32 challengePeriod, bool aboveMax) public {
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        if (aboveMax) {
            cfg.challengePeriod = uint32(bound(uint256(challengePeriod), uint256(_MAX_DURATION) + 1, type(uint32).max));
            cfg.evidenceTTL = _MAX_DURATION;
        } else {
            cfg.challengePeriod = uint32(bound(uint256(challengePeriod), 0, _MIN_CHALLENGE_PERIOD - 1));
            cfg.evidenceTTL = _MIN_CHALLENGE_PERIOD;
        }

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-CHALLENGE"), cfg);
    }

    /// @notice evidenceTTL < challengePeriod or > 30 days must revert with InvalidPolicy.
    function testFuzz_registerPolicy_invalidEvidenceTTLReverts(
        uint32 challengePeriodSeed,
        uint32 ttlSeed,
        bool aboveMax
    ) public {
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        uint32 challengePeriod =
            uint32(bound(uint256(challengePeriodSeed), _MIN_CHALLENGE_PERIOD, _MAX_DURATION));
        cfg.challengePeriod = challengePeriod;

        if (aboveMax) {
            cfg.evidenceTTL = uint32(bound(uint256(ttlSeed), uint256(_MAX_DURATION) + 1, type(uint32).max));
        } else {
            cfg.evidenceTTL = uint32(bound(uint256(ttlSeed), 0, challengePeriod - 1));
        }

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-TTL"), cfg);
    }

    /// @notice minAgreementBps <= 5000 or > 10000 must revert with InvalidPolicy.
    function testFuzz_registerPolicy_invalidMinAgreementBpsReverts(uint16 bpsSeed, bool aboveMax) public {
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        if (aboveMax) {
            cfg.minAgreementBps = uint16(bound(uint256(bpsSeed), 10_001, type(uint16).max));
        } else {
            cfg.minAgreementBps = uint16(bound(uint256(bpsSeed), 0, 5_000));
        }

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-AGREEMENT-BPS"), cfg);
    }

    /// @notice minParticipationBps > 10000 must revert with InvalidPolicy.
    function testFuzz_registerPolicy_invalidMinParticipationBpsReverts(uint16 bpsSeed) public {
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        cfg.minParticipationBps = uint16(bound(uint256(bpsSeed), 10_001, type(uint16).max));

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-PARTICIPATION-BPS"), cfg);
    }

    /// @notice minParticipants == 0 or > 16, and minAgreeing == 0 or > minParticipants must revert.
    function testFuzz_registerPolicy_invalidQuorumCountsRevert(uint16 pSeed, uint16 aSeed, uint8 mode) public {
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        uint256 m = mode % 4;
        if (m == 0) {
            cfg.minParticipants = 0;
        } else if (m == 1) {
            cfg.minParticipants = uint16(bound(uint256(pSeed), _MAX_SOURCES + 1, type(uint16).max));
        } else if (m == 2) {
            cfg.minParticipants = uint16(bound(uint256(pSeed), 1, _MAX_SOURCES));
            cfg.minAgreeing = 0;
        } else {
            cfg.minParticipants = uint16(bound(uint256(pSeed), 1, _MAX_SOURCES));
            cfg.minAgreeing = uint16(bound(uint256(aSeed), cfg.minParticipants + 1, type(uint16).max));
        }

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-QUORUM"), cfg);
    }

    /// @notice resolutionTimeout == 0 or > 30 days, zero resolver, and EOA verifier must revert.
    function testFuzz_registerPolicy_invalidTimeoutResolverOrVerifierReverts(uint32 timeoutSeed, address eoa) public {
        // 1. resolutionTimeout == 0
        IArkRegistry.PolicyConfig memory cfg = _validBaseConfig();
        cfg.resolutionTimeout = 0;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-RES-ZERO"), cfg);

        // 2. resolutionTimeout > MAX_DURATION
        cfg.resolutionTimeout = uint32(bound(uint256(timeoutSeed), uint256(_MAX_DURATION) + 1, type(uint32).max));
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-RES-HIGH"), cfg);

        // 3. resolver == address(0)
        cfg = _validBaseConfig();
        cfg.resolver = address(0);
        vm.expectRevert(IArkRegistry.ZeroAddress.selector);
        registry.registerPolicy(keccak256("BAD-RESOLVER"), cfg);

        // 4. non-zero verifier with no code
        vm.assume(eoa != address(0) && eoa.code.length == 0);
        cfg = _validBaseConfig();
        cfg.verifier = eoa;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("BAD-VERIFIER"), cfg);
    }
}
