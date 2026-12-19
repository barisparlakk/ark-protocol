// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ArkRegistry} from "../src/ArkRegistry.sol";
import {ArkEvidence} from "../src/ArkEvidence.sol";
import {ArkStateEngine} from "../src/ArkStateEngine.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 timestamp) external;
}

contract ArkProtocolTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    ArkRegistry private registry;
    ArkEvidence private evidence;
    ArkStateEngine private engine;

    uint256 private keyA = 0xA11CE;
    uint256 private keyB = 0xB0B;
    address private signerA;
    address private signerB;

    bytes32 private constant SCHEMA = keccak256("API_HEALTH_V1");
    bytes32 private constant POLICY = keccak256("TWO_SOURCE_POLICY");
    bytes32 private constant SUBJECT = keccak256("production-api");
    bytes32 private constant UNKNOWN = keccak256("UNKNOWN");
    bytes32 private constant HEALTHY = keccak256("HEALTHY");
    bytes32 private constant OFFLINE = keccak256("OFFLINE");
    bytes32 private constant SOURCE_A = keccak256("monitor-a");
    bytes32 private constant SOURCE_B = keccak256("monitor-b");

    function setUp() public {
        signerA = vm.addr(keyA);
        signerB = vm.addr(keyB);

        registry = new ArkRegistry(address(this));
        bytes32[] memory states = new bytes32[](3);
        states[0] = UNKNOWN;
        states[1] = HEALTHY;
        states[2] = OFFLINE;
        registry.registerSchema(SCHEMA, states, UNKNOWN);
        registry.registerPolicy(POLICY, SCHEMA, 2, 2, 10_000, 120, 30, address(0), address(this));
        registry.createSubject(SUBJECT, SCHEMA, POLICY, keccak256("metadata"));
        registry.configureSource(SUBJECT, SOURCE_A, signerA, true);
        registry.configureSource(SUBJECT, SOURCE_B, signerB, true);

        evidence = new ArkEvidence(address(registry));
        engine = new ArkStateEngine(address(registry), address(evidence));
        vm.warp(1_000);
    }

    function _submit(uint256 key, bytes32 sourceId, bytes32 outcome, bytes32 evidenceHash)
        private returns (bytes32 id)
    {
        address signer = vm.addr(key);
        uint256 nonce = evidence.nonces(signer);
        bytes32 digest = evidence.evidenceDigest(
            SUBJECT, sourceId, evidenceHash, outcome, uint64(block.timestamp),
            uint64(block.timestamp + 90), nonce
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        bytes memory sig = abi.encodePacked(r, s, v);
        id = evidence.submitEvidence(
            SUBJECT, sourceId, evidenceHash, outcome, uint64(block.timestamp),
            uint64(block.timestamp + 90), nonce, sig
        );
    }

    function testEvidenceAndTransitionLifecycle() public {
        bytes32 e1 = _submit(keyA, SOURCE_A, OFFLINE, keccak256("report-a"));
        bytes32 e2 = _submit(keyB, SOURCE_B, OFFLINE, keccak256("report-b"));

        bytes32[] memory ids = new bytes32[](2);
        ids[0] = e1;
        ids[1] = e2;

        bytes32 proposalId = engine.proposeTransition(SUBJECT, OFFLINE, ids);

        (,,,,,,,, ArkStateEngine.ProposalStatus status,) = engine.proposals(proposalId);
        require(status == ArkStateEngine.ProposalStatus.Pending, "not pending");

        vm.warp(block.timestamp + 31);
        engine.finalize(proposalId);

        ArkStateEngine.StateRecord memory state = engine.getState(SUBJECT);
        require(state.currentState == OFFLINE, "wrong state");
        require(state.version == 1, "wrong version");
    }

    function testChallengeAndRejectProposal() public {
        bytes32 e1 = _submit(keyA, SOURCE_A, OFFLINE, keccak256("report-a"));
        bytes32 e2 = _submit(keyB, SOURCE_B, OFFLINE, keccak256("report-b"));
        bytes32[] memory ids = new bytes32[](2);
        ids[0] = e1;
        ids[1] = e2;

        bytes32 proposalId = engine.proposeTransition(SUBJECT, OFFLINE, ids);
        engine.challenge(proposalId, keccak256("counter-evidence"));
        engine.resolveDispute(proposalId, false);

        (,,,,,,,, ArkStateEngine.ProposalStatus status,) = engine.proposals(proposalId);
        require(status == ArkStateEngine.ProposalStatus.Rejected, "not rejected");
    }

    function testInsufficientEvidenceCannotTransition() public {
        bytes32 e1 = _submit(keyA, SOURCE_A, OFFLINE, keccak256("report-a"));
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = e1;

        (bool ok,) = address(engine).call(
            abi.encodeCall(ArkStateEngine.proposeTransition, (SUBJECT, OFFLINE, ids))
        );
        require(!ok, "insufficient evidence accepted");
    }

    function testInitialStateIsAvailableBeforeInitialization() public view {
        ArkStateEngine.StateRecord memory state = engine.getState(SUBJECT);
        require(state.currentState == UNKNOWN, "wrong initial state");
        require(!state.initialized, "should be lazy initialized");
    }
}
