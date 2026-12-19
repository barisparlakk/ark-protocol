// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {ArkRegistry} from "../src/ArkRegistry.sol";
import {ArkEvidence} from "../src/ArkEvidence.sol";
import {ArkStateEngine} from "../src/ArkStateEngine.sol";
import {ArkHub} from "../src/ArkHub.sol";

/// @notice Deploys the four ARK core modules and wires them into ArkHub.
/// @dev Env:
///      PRIVATE_KEY     deployer key (required). Becomes the registry owner and the initial hub owner.
///      ARK_HUB_OWNER   optional final hub owner; hub ownership is transferred after wiring.
///
///      Writes `deployments/<chainId>.pending.json` with status "simulated". Forge runs this code
///      before any transaction is sent, so the script cannot know whether a broadcast succeeded.
///      `script/finalize-manifest.sh` promotes the pending file to `deployments/<chainId>.json`
///      once it has checked the broadcast receipts and on-chain code.
contract Deploy is Script {
    struct Deployment {
        ArkRegistry registry;
        ArkEvidence evidence;
        ArkStateEngine stateEngine;
        ArkHub hub;
    }

    error HubOwnerMismatch();

    function run() external returns (Deployment memory d) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address hubOwner = vm.envOr("ARK_HUB_OWNER", deployer);

        vm.startBroadcast(deployerKey);
        d = _deployCore(deployer);
        d.hub.setModules(address(d.registry), address(d.evidence), address(d.stateEngine));
        if (hubOwner != deployer) d.hub.transferOwnership(hubOwner);
        vm.stopBroadcast();

        if (d.hub.owner() != hubOwner) revert HubOwnerMismatch();

        _writePendingManifest(d, deployer, hubOwner);
        _log(d, deployer, hubOwner);
    }

    /// @dev The only place that knows constructor signatures. Update here if they change.
    ///      ArkRegistry(address initialOwner)
    ///      ArkEvidence(address registry)
    ///      ArkStateEngine(address registry, address evidence)
    ///      ArkHub(address initialOwner)
    function _deployCore(address owner) internal returns (Deployment memory d) {
        d.registry = new ArkRegistry(owner);
        d.evidence = new ArkEvidence(address(d.registry));
        d.stateEngine = new ArkStateEngine(address(d.registry), address(d.evidence));
        d.hub = new ArkHub(owner);
    }

    function _writePendingManifest(Deployment memory d, address deployer, address hubOwner) internal {
        string memory contracts = "contracts";
        _serializeContract(contracts, "ArkRegistry", address(d.registry));
        _serializeContract(contracts, "ArkEvidence", address(d.evidence));
        _serializeContract(contracts, "ArkStateEngine", address(d.stateEngine));
        contracts = _serializeContract(contracts, "ArkHub", address(d.hub));

        string memory owners = "owners";
        vm.serializeAddress(owners, "registry", deployer);
        owners = vm.serializeAddress(owners, "hub", hubOwner);

        string memory root = "manifest";
        vm.serializeUint(root, "manifestVersion", 1);
        vm.serializeString(root, "status", "simulated");
        vm.serializeUint(root, "chainId", block.chainid);
        vm.serializeAddress(root, "deployer", deployer);
        vm.serializeUint(root, "simulatedAt", block.timestamp);
        vm.serializeString(root, "owners", owners);
        string memory json = vm.serializeString(root, "contracts", contracts);

        string memory path =
            string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".pending.json");
        vm.writeJson(json, path);
        console2.log("pending manifest:", path);
    }

    function _serializeContract(string memory parent, string memory name, address target)
        internal
        returns (string memory)
    {
        string memory key = string.concat("contract.", name);
        vm.serializeAddress(key, "address", target);
        string memory entry = vm.serializeBytes32(key, "runtimeCodehash", target.codehash);
        return vm.serializeString(parent, name, entry);
    }

    function _log(Deployment memory d, address deployer, address hubOwner) internal pure {
        console2.log("deployer       ", deployer);
        console2.log("hub owner      ", hubOwner);
        console2.log("ArkRegistry    ", address(d.registry));
        console2.log("ArkEvidence    ", address(d.evidence));
        console2.log("ArkStateEngine ", address(d.stateEngine));
        console2.log("ArkHub         ", address(d.hub));
    }
}
