// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkEvidence} from "../../src/interfaces/IArkEvidence.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

/// @notice Shared fixture: API-health schema, one subject with three monitors (A, B, C).
/// Default policy: minParticipants 2, minAgreeing 2, minAgreementBps 6000, TTL 120s,
/// challenge 60s, resolution timeout 60s, no verifier.
abstract contract ArkTestBase is Test {
    ArkRegistry internal registry;
    ArkEvidence internal evidence;
    ArkStateEngine internal engine;

    address internal owner = address(this);
    address internal creator = makeAddr("creator");
    address internal resolver = makeAddr("resolver");
    address internal stranger = makeAddr("stranger");

    uint256 internal keyA = 0xA11CE;
    uint256 internal keyB = 0xB0B;
    uint256 internal keyC = 0xC0FFEE;
    uint256 internal keyD = 0xD00D;
    address internal signerA;
    address internal signerB;
    address internal signerC;
    address internal signerD;

    bytes32 internal constant SCHEMA = keccak256("API_HEALTH_V1");
    bytes32 internal constant POLICY = keccak256("API_HEALTH_POLICY_V1");
    bytes32 internal constant SALT = keccak256("production-api");
    bytes32 internal constant UNKNOWN = keccak256("UNKNOWN");
    bytes32 internal constant HEALTHY = keccak256("HEALTHY");
    bytes32 internal constant OFFLINE = keccak256("OFFLINE");
    bytes32 internal constant SOURCE_A = keccak256("monitor-a");
    bytes32 internal constant SOURCE_B = keccak256("monitor-b");
    bytes32 internal constant SOURCE_C = keccak256("monitor-c");

    uint32 internal constant TTL = 120;
    uint32 internal constant CHALLENGE = 60;
    uint32 internal constant RESOLUTION = 60;
    uint64 internal constant VALIDITY = 90;
    uint256 internal constant T0 = 1_000;

    bytes32 internal subject;
    /// @dev Signer-chosen nonce for `_submitFor`. The evidence module does not order nonces; the
    ///      fixture just makes every payload distinct.
    uint256 internal nextNonce;

    function setUp() public virtual {
        vm.warp(T0);
        signerA = vm.addr(keyA);
        signerB = vm.addr(keyB);
        signerC = vm.addr(keyC);
        signerD = vm.addr(keyD);

        registry = new ArkRegistry(owner);
        evidence = new ArkEvidence(address(registry));
        engine = new ArkStateEngine(address(registry), address(evidence));

        registry.registerSchema(SCHEMA, _states(), UNKNOWN);
        registry.registerPolicy(POLICY, _config(2, 2, 6_000));

        vm.startPrank(creator);
        subject = registry.createSubject(SALT, POLICY, keccak256("metadata"));
        registry.configureSource(subject, SOURCE_A, signerA, true);
        registry.configureSource(subject, SOURCE_B, signerB, true);
        registry.configureSource(subject, SOURCE_C, signerC, true);
        vm.stopPrank();

        vm.warp(T0 + 10);
    }

    // ------------------------------------------------------------- fixtures

    function _states() internal pure returns (bytes32[] memory states) {
        states = new bytes32[](3);
        states[0] = UNKNOWN;
        states[1] = HEALTHY;
        states[2] = OFFLINE;
    }

    function _config(uint16 minParticipants, uint16 minAgreeing, uint16 bps)
        internal
        view
        returns (IArkRegistry.PolicyConfig memory)
    {
        return IArkRegistry.PolicyConfig({
            schemaId: SCHEMA,
            previousPolicyId: bytes32(0),
            minParticipants: minParticipants,
            minAgreeing: minAgreeing,
            minAgreementBps: bps,
            minParticipationBps: 0,
            evidenceTTL: TTL,
            challengePeriod: CHALLENGE,
            resolutionTimeout: RESOLUTION,
            verifier: address(0),
            resolver: resolver
        });
    }

    /// @dev Registers a fresh policy and creates a new subject with sources A, B, C under it.
    function _subjectWithPolicy(bytes32 policyId, IArkRegistry.PolicyConfig memory config, bytes32 salt)
        internal
        returns (bytes32 subjectId)
    {
        registry.registerPolicy(policyId, config);
        vm.startPrank(creator);
        subjectId = registry.createSubject(salt, policyId, keccak256("metadata"));
        registry.configureSource(subjectId, SOURCE_A, signerA, true);
        registry.configureSource(subjectId, SOURCE_B, signerB, true);
        registry.configureSource(subjectId, SOURCE_C, signerC, true);
        vm.stopPrank();
        vm.warp(vm.getBlockTimestamp() + 1);
    }

    // ------------------------------------------------------------- signing

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _signEvidence(
        uint256 key,
        bytes32 subjectId,
        bytes32 sourceId,
        bytes32 evidenceHash,
        bytes32 outcome,
        uint64 observedAt,
        uint64 validUntil,
        uint256 nonce
    ) internal view returns (bytes memory) {
        return _sign(
            key, evidence.hashEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce)
        );
    }

    function _submitFor(bytes32 subjectId, uint256 key, bytes32 sourceId, bytes32 outcome)
        internal
        returns (bytes32 id)
    {
        uint64 observedAt = _now();
        uint64 validUntil = observedAt + VALIDITY;
        uint256 nonce = nextNonce++;
        bytes32 evidenceHash = keccak256(abi.encode("report", sourceId, observedAt, nonce));
        bytes memory sig = _signEvidence(key, subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce);
        id = evidence.submitEvidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce, sig);
    }

    function _submit(uint256 key, bytes32 sourceId, bytes32 outcome) internal returns (bytes32) {
        return _submitFor(subject, key, sourceId, outcome);
    }

    /// @dev A and B report `outcome`; returns the proposal id for `outcome`.
    function _proposeWithTwo(bytes32 outcome) internal returns (bytes32) {
        _submit(keyA, SOURCE_A, outcome);
        _submit(keyB, SOURCE_B, outcome);
        return engine.proposeTransition(subject, outcome);
    }

    /// @dev Under via_ir `block.timestamp` may be cached across `vm.warp`; read it from the VM.
    function _now() internal view returns (uint64) {
        return uint64(vm.getBlockTimestamp());
    }

    function _warp(uint256 timestamp) internal {
        vm.warp(timestamp);
    }

    function _skip(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    function _ids(bytes32 a) internal pure returns (bytes32[] memory ids) {
        ids = new bytes32[](1);
        ids[0] = a;
    }

    function _ids(bytes32 a, bytes32 b) internal pure returns (bytes32[] memory ids) {
        ids = new bytes32[](2);
        ids[0] = a;
        ids[1] = b;
    }

    function _ids(bytes32 a, bytes32 b, bytes32 c) internal pure returns (bytes32[] memory ids) {
        ids = new bytes32[](3);
        ids[0] = a;
        ids[1] = b;
        ids[2] = c;
    }

    function _proposal(bytes32 proposalId) internal view returns (IArkStateEngine.Proposal memory) {
        return engine.getProposal(proposalId);
    }

    function _status(bytes32 proposalId) internal view returns (IArkStateEngine.ProposalStatus) {
        return engine.getProposal(proposalId).status;
    }
}
