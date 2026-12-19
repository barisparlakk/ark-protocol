// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {ArkRegistry} from "../src/ArkRegistry.sol";
import {IArkRegistry} from "../src/interfaces/IArkRegistry.sol";
import {ApiHealthDemo as D} from "./ApiHealthDemo.sol";

/// @notice Registers the API health demo on an existing deployment. Run after Deploy + finalize.
/// @dev Env:
///      PRIVATE_KEY          registry owner key (required). Also becomes the demo subject creator,
///                           which is the only account allowed to configure its sources.
///      MONITOR_SIGNER_1..3  monitor signer addresses (required, pairwise distinct). Addresses only.
///      ARK_RESOLVER         optional dispute resolver for the demo policy; defaults to the broadcaster.
///      ARK_REGISTRY         optional registry address; defaults to `deployments/<chainId>.json`.
///
///      Writes `deployments/<chainId>.demo.pending.json` (status "simulated"). Forge runs this code
///      before sending anything, so `script/finalize-manifest.sh --demo` checks the receipts and
///      reads the demo back from chain before merging it into the manifest's `demo` section.
///
///      Not re-runnable against the same registry: schemas and policies are immutable and their
///      ids are fixed, so a second run reverts with `SchemaAlreadyExists`.
contract SetupDemo is Script {
    // The ids this script registers. All demo parameters live in script/ApiHealthDemo.sol.
    bytes32 public constant SCHEMA_ID = D.SCHEMA_ID;
    bytes32 public constant POLICY_ID = D.POLICY_ID;
    bytes32 public constant SUBJECT_SALT = D.SUBJECT_SALT;

    error NotRegistryOwner(address broadcaster, address owner);
    error NoRegistryCode(address registry);
    error DuplicateMonitorSigner(address signer);
    error SubjectIdMismatch(bytes32 returned, bytes32 expected);

    function policyConfig(address resolver) public pure returns (IArkRegistry.PolicyConfig memory) {
        return IArkRegistry.PolicyConfig({
            schemaId: SCHEMA_ID,
            previousPolicyId: bytes32(0),
            minParticipants: D.MIN_PARTICIPANTS,
            minAgreeing: D.MIN_AGREEING,
            minAgreementBps: D.MIN_AGREEMENT_BPS,
            minParticipationBps: 0, // disabled: the demo has exactly three always-on monitors
            evidenceTTL: D.EVIDENCE_TTL,
            challengePeriod: D.CHALLENGE_PERIOD,
            resolutionTimeout: D.RESOLUTION_TIMEOUT,
            verifier: address(0), // no external verifier for the demo
            resolver: resolver
        });
    }

    function run() external returns (bytes32 subjectId) {
        uint256 key = vm.envUint("PRIVATE_KEY");
        address broadcaster = vm.addr(key);
        address resolver = vm.envOr("ARK_RESOLVER", broadcaster);
        address[3] memory signers =
            [vm.envAddress("MONITOR_SIGNER_1"), vm.envAddress("MONITOR_SIGNER_2"), vm.envAddress("MONITOR_SIGNER_3")];
        // The registry binds a signer to at most one active source per subject.
        if (signers[0] == signers[1] || signers[0] == signers[2]) revert DuplicateMonitorSigner(signers[0]);
        if (signers[1] == signers[2]) revert DuplicateMonitorSigner(signers[1]);

        ArkRegistry registry = ArkRegistry(_registryAddress());
        if (address(registry).code.length == 0) revert NoRegistryCode(address(registry));
        if (registry.owner() != broadcaster) revert NotRegistryOwner(broadcaster, registry.owner());

        bytes32[] memory states = new bytes32[](4);
        states[0] = D.UNKNOWN;
        states[1] = D.HEALTHY;
        states[2] = D.DEGRADED;
        states[3] = D.OFFLINE;
        bytes32[3] memory sourceIds = D.sourceIds();
        bytes32 expectedSubjectId = registry.computeSubjectId(broadcaster, SUBJECT_SALT);

        vm.startBroadcast(key);
        registry.registerSchema(SCHEMA_ID, states, D.UNKNOWN);
        registry.registerPolicy(POLICY_ID, policyConfig(resolver));
        subjectId = registry.createSubject(SUBJECT_SALT, POLICY_ID, D.SUBJECT_METADATA_HASH);
        for (uint256 i; i < 3; ++i) {
            registry.configureSource(subjectId, sourceIds[i], signers[i], true);
        }
        vm.stopBroadcast();

        if (subjectId != expectedSubjectId) revert SubjectIdMismatch(subjectId, expectedSubjectId);

        _writePendingDemo(address(registry), broadcaster, resolver, subjectId, sourceIds, signers);

        console2.log("registry   ", address(registry));
        console2.log("creator    ", broadcaster);
        console2.log("resolver   ", resolver);
        console2.log("schemaId   ", vm.toString(SCHEMA_ID));
        console2.log("policyId   ", vm.toString(POLICY_ID));
        console2.log("subjectId  ", vm.toString(subjectId));
        for (uint256 i; i < 3; ++i) {
            console2.log("source     ", vm.toString(sourceIds[i]), signers[i]);
        }
    }

    function _writePendingDemo(
        address registry,
        address creator,
        address resolver,
        bytes32 subjectId,
        bytes32[3] memory sourceIds,
        address[3] memory signers
    ) internal {
        string memory policy = "demo.policy";
        vm.serializeBytes32(policy, "policyId", POLICY_ID);
        vm.serializeString(policy, "name", "API_HEALTH_V1/policy/v1");
        vm.serializeBytes32(policy, "previousPolicyId", bytes32(0));
        vm.serializeUint(policy, "minParticipants", D.MIN_PARTICIPANTS);
        vm.serializeUint(policy, "minAgreeing", D.MIN_AGREEING);
        vm.serializeUint(policy, "minAgreementBps", D.MIN_AGREEMENT_BPS);
        vm.serializeUint(policy, "minParticipationBps", 0);
        vm.serializeUint(policy, "evidenceTTL", D.EVIDENCE_TTL);
        vm.serializeUint(policy, "challengePeriod", D.CHALLENGE_PERIOD);
        vm.serializeUint(policy, "resolutionTimeout", D.RESOLUTION_TIMEOUT);
        vm.serializeAddress(policy, "verifier", address(0));
        policy = vm.serializeAddress(policy, "resolver", resolver);

        string memory schema = "demo.schema";
        vm.serializeBytes32(schema, "schemaId", SCHEMA_ID);
        vm.serializeString(schema, "name", "API_HEALTH_V1");
        vm.serializeString(schema, "initialState", "UNKNOWN");
        string[] memory stateNames = new string[](4);
        stateNames[0] = "UNKNOWN";
        stateNames[1] = "HEALTHY";
        stateNames[2] = "DEGRADED";
        stateNames[3] = "OFFLINE";
        schema = vm.serializeString(schema, "states", stateNames);

        string memory sources = "demo.sources";
        string[3] memory names = D.sourceNames();
        for (uint256 i; i < 3; ++i) {
            string memory entryKey = string.concat("demo.source.", names[i]);
            vm.serializeBytes32(entryKey, "sourceId", sourceIds[i]);
            string memory entry = vm.serializeAddress(entryKey, "signer", signers[i]);
            sources = vm.serializeString("demo.sources", names[i], entry);
        }

        string memory root = "demo";
        vm.serializeString(root, "status", "simulated");
        vm.serializeUint(root, "chainId", block.chainid);
        vm.serializeAddress(root, "registry", registry);
        vm.serializeAddress(root, "creator", creator);
        vm.serializeAddress(root, "resolver", resolver);
        vm.serializeBytes32(root, "subjectId", subjectId);
        vm.serializeBytes32(root, "subjectSalt", SUBJECT_SALT);
        vm.serializeString(root, "subjectSaltPreimage", D.SUBJECT_SALT_PREIMAGE);
        vm.serializeBytes32(root, "metadataHash", D.SUBJECT_METADATA_HASH);
        vm.serializeString(root, "schema", schema);
        vm.serializeString(root, "policy", policy);
        string memory json = vm.serializeString(root, "sources", sources);

        string memory path =
            string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".demo.pending.json");
        vm.writeJson(json, path);
        console2.log("pending demo manifest:", path);
    }

    function _registryAddress() internal view returns (address) {
        address fromEnv = vm.envOr("ARK_REGISTRY", address(0));
        if (fromEnv != address(0)) return fromEnv;
        string memory path = string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
        return vm.parseJsonAddress(vm.readFile(path), ".contracts.ArkRegistry.address");
    }
}
