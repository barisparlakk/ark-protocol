// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";
import {ArkStrictHandler} from "./handlers/ArkStrictHandler.sol";

/// @notice Narrower invariant campaign with `fail_on_revert = true`: any unexpected revert when
///         documented preconditions hold fails immediately.
contract ArkStrictInvariantTest is StdInvariant, Test {
    ArkRegistry internal registry;
    ArkEvidence internal evidence;
    ArkStateEngine internal engine;
    ArkStrictHandler internal handler;

    address internal creator = makeAddr("strict-creator");
    address internal resolver = makeAddr("strict-resolver");
    address internal relayer = makeAddr("strict-relayer");

    bytes32 internal constant SCHEMA_ID = keccak256("STRICT_SCHEMA_V1");
    bytes32 internal constant POLICY_ID = keccak256("STRICT_POLICY_V1");

    bytes32 internal constant STATE_UNKNOWN = keccak256("UNKNOWN");
    bytes32 internal constant STATE_HEALTHY = keccak256("HEALTHY");
    bytes32 internal constant STATE_OFFLINE = keccak256("OFFLINE");
    bytes32 internal constant STATE_DEGRADED = keccak256("DEGRADED");

    bytes32 internal subjectId;
    bytes32[4] internal states;
    bytes32[4] internal sourceIds;
    uint256[4] internal sourceKeys;

    function setUp() public {
        vm.warp(1_000);

        registry = new ArkRegistry(address(this));
        evidence = new ArkEvidence(address(registry));
        engine = new ArkStateEngine(address(registry), address(evidence));

        states = [STATE_UNKNOWN, STATE_HEALTHY, STATE_OFFLINE, STATE_DEGRADED];
        bytes32[] memory stateList = new bytes32[](4);
        for (uint256 i; i < 4; ++i) {
            stateList[i] = states[i];
        }
        registry.registerSchema(SCHEMA_ID, stateList, STATE_UNKNOWN);

        registry.registerPolicy(
            POLICY_ID,
            IArkRegistry.PolicyConfig({
                schemaId: SCHEMA_ID,
                previousPolicyId: bytes32(0),
                minParticipants: 2,
                minAgreeing: 2,
                minAgreementBps: 6_000,
                minParticipationBps: 5_000,
                evidenceTTL: 180,
                challengePeriod: 60,
                resolutionTimeout: 60,
                verifier: address(0),
                resolver: resolver
            })
        );

        sourceIds =
            [keccak256("strict-src-0"), keccak256("strict-src-1"), keccak256("strict-src-2"), keccak256("strict-src-3")];
        sourceKeys = [uint256(0xB001), 0xB002, 0xB003, 0xB004];

        vm.startPrank(creator);
        subjectId = registry.createSubject(keccak256("strict-sub"), POLICY_ID, keccak256("strict-meta"));
        for (uint256 i; i < 4; ++i) {
            registry.configureSource(subjectId, sourceIds[i], vm.addr(sourceKeys[i]), true);
        }
        vm.stopPrank();

        vm.warp(1_010);

        handler = new ArkStrictHandler(
            registry,
            evidence,
            engine,
            creator,
            resolver,
            relayer,
            subjectId,
            POLICY_ID,
            states,
            sourceIds,
            sourceKeys
        );

        targetContract(address(handler));
    }

    /// @notice Actions whose preconditions hold never revert, and on-chain state always matches
    ///         the handler's ghost model and schema.
    /// forge-config: default.invariant.fail-on-revert = true
    /// forge-config: ci.invariant.fail-on-revert = true
    function invariant_preconditionedActionsNeverRevertAndMatchState() public view {
        IArkStateEngine.StateRecord memory st = engine.getState(subjectId);
        assertEq(st.currentState, handler.expectedState(), "currentState diverged in strict campaign");
        assertEq(st.version, handler.expectedVersion(), "version diverged in strict campaign");
        assertTrue(registry.isValidState(SCHEMA_ID, st.currentState), "state not in schema");
    }
}
