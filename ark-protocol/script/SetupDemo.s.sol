// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {ArkRegistry} from "../src/ArkRegistry.sol";

/// @notice Registers the API health demo on an existing deployment. Run after Deploy + finalize.
/// @dev Env:
///      PRIVATE_KEY          registry owner key (required). Also becomes the demo subject creator,
///                           which is the only account allowed to configure its sources.
///      MONITOR_SIGNER_1..3  monitor signer addresses (required). Addresses only, never keys.
///      ARK_RESOLVER         optional dispute resolver for the demo policy; defaults to the broadcaster.
///      ARK_REGISTRY         optional registry address; defaults to `deployments/<chainId>.json`.
///
///      Not re-runnable against the same registry: schemas, policies and subjects are immutable
///      and their ids are fixed, so a second run reverts on registerSchema.
contract SetupDemo is Script {
    // Schema: API_HEALTH_V1. State ids are keccak256 of the state name.
    bytes32 public constant SCHEMA_ID = keccak256("API_HEALTH_V1");
    bytes32 public constant UNKNOWN = keccak256("UNKNOWN");
    bytes32 public constant HEALTHY = keccak256("HEALTHY");
    bytes32 public constant DEGRADED = keccak256("DEGRADED");
    bytes32 public constant OFFLINE = keccak256("OFFLINE");

    // Policy: immutable. A changed policy gets a new id (…/v2); it is never edited in place.
    bytes32 public constant POLICY_ID = keccak256("API_HEALTH_V1/policy/v1");
    uint16 public constant MIN_EVIDENCE = 2;
    uint16 public constant MIN_SOURCES = 2;
    // Agreement check is `matching * 10_000 >= submitted * bps`: 2 of 3 needs bps <= 6_666 (20_000 >= 19_998).
    uint16 public constant MIN_AGREEMENT_BPS = 6_666;
    uint32 public constant EVIDENCE_TTL = 300; // seconds
    uint32 public constant CHALLENGE_PERIOD = 120; // seconds

    // Subject and its monitor sources.
    bytes32 public constant SUBJECT_ID = keccak256("ark-demo/api-health/status-api");
    bytes32 public constant SUBJECT_METADATA_HASH =
        keccak256("ark-demo: public status API health, monitored by three independent probes");
    bytes32 public constant SOURCE_1 = keccak256("monitor-1");
    bytes32 public constant SOURCE_2 = keccak256("monitor-2");
    bytes32 public constant SOURCE_3 = keccak256("monitor-3");

    error NotRegistryOwner(address broadcaster, address owner);
    error NoRegistryCode(address registry);

    function run() external {
        uint256 key = vm.envUint("PRIVATE_KEY");
        address broadcaster = vm.addr(key);
        address resolver = vm.envOr("ARK_RESOLVER", broadcaster);
        address[3] memory signers =
            [vm.envAddress("MONITOR_SIGNER_1"), vm.envAddress("MONITOR_SIGNER_2"), vm.envAddress("MONITOR_SIGNER_3")];

        ArkRegistry registry = ArkRegistry(_registryAddress());
        if (address(registry).code.length == 0) revert NoRegistryCode(address(registry));
        if (registry.owner() != broadcaster) revert NotRegistryOwner(broadcaster, registry.owner());

        bytes32[] memory states = new bytes32[](4);
        states[0] = UNKNOWN;
        states[1] = HEALTHY;
        states[2] = DEGRADED;
        states[3] = OFFLINE;
        bytes32[3] memory sourceIds = [SOURCE_1, SOURCE_2, SOURCE_3];

        vm.startBroadcast(key);
        registry.registerSchema(SCHEMA_ID, states, UNKNOWN);
        registry.registerPolicy(
            POLICY_ID,
            SCHEMA_ID,
            MIN_EVIDENCE,
            MIN_SOURCES,
            MIN_AGREEMENT_BPS,
            EVIDENCE_TTL,
            CHALLENGE_PERIOD,
            address(0), // no external verifier for the demo
            resolver
        );
        registry.createSubject(SUBJECT_ID, SCHEMA_ID, POLICY_ID, SUBJECT_METADATA_HASH);
        for (uint256 i; i < 3; ++i) {
            registry.configureSource(SUBJECT_ID, sourceIds[i], signers[i], true);
        }
        vm.stopBroadcast();

        console2.log("registry   ", address(registry));
        console2.log("resolver   ", resolver);
        console2.log("schemaId   ", vm.toString(SCHEMA_ID));
        console2.log("policyId   ", vm.toString(POLICY_ID));
        console2.log("subjectId  ", vm.toString(SUBJECT_ID));
        for (uint256 i; i < 3; ++i) {
            console2.log("source     ", vm.toString(sourceIds[i]), signers[i]);
        }
    }

    function _registryAddress() internal view returns (address) {
        address fromEnv = vm.envOr("ARK_REGISTRY", address(0));
        if (fromEnv != address(0)) return fromEnv;
        string memory path = string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
        return vm.parseJsonAddress(vm.readFile(path), ".contracts.ArkRegistry.address");
    }
}
