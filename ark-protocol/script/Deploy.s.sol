// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {ArkRegistry} from "../src/ArkRegistry.sol";
import {ArkEvidence} from "../src/ArkEvidence.sol";
import {ArkStateEngine} from "../src/ArkStateEngine.sol";
import {ArkHub} from "../src/ArkHub.sol";

/// @notice Deploys the four ARK core modules and wires them into ArkHub.
/// @dev Env:
///      PRIVATE_KEY     deployer key (required). Constructs every module, owns ArkRegistry and ArkHub,
///                      and calls `hub.setModules`.
///      ARK_OWNER       optional final owner of BOTH ArkRegistry and ArkHub. Ownership is two-step:
///                      the script only starts the transfer (`pendingOwner`); ARK_OWNER must call
///                      `acceptOwnership()` on each contract. Run SetupDemo before accepting, since
///                      it needs the registry owner's key.
///      ARK_HUB_OWNER   removed in ABI v1 (the hub and the registry must share one owner); the
///                      script refuses to run if it is still set.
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

    error LegacyHubOwnerVariable();
    error OwnershipMismatch(address registryOwner, address hubOwner, address expected);
    error PendingOwnerMismatch(address registryPending, address hubPending, address expected);
    error WiringMismatch();

    function run() external returns (Deployment memory d) {
        if (vm.envExists("ARK_HUB_OWNER")) revert LegacyHubOwnerVariable();
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address finalOwner = vm.envOr("ARK_OWNER", deployer);
        // address(0) would mean "cancel"; never a valid final owner.
        address pendingOwner = finalOwner == deployer ? address(0) : finalOwner;

        vm.startBroadcast(deployerKey);
        d = _deployCore(deployer);
        d.hub.setModules(address(d.registry), address(d.evidence), address(d.stateEngine));
        if (pendingOwner != address(0)) {
            d.registry.transferOwnership(pendingOwner);
            d.hub.transferOwnership(pendingOwner);
        }
        vm.stopBroadcast();

        _check(d, deployer, pendingOwner);
        _writePendingManifest(d, deployer, pendingOwner);
        _log(d, deployer, pendingOwner);
    }

    function _check(Deployment memory d, address deployer, address pendingOwner) internal view {
        if (d.registry.owner() != deployer || d.hub.owner() != deployer) {
            revert OwnershipMismatch(d.registry.owner(), d.hub.owner(), deployer);
        }
        if (d.registry.pendingOwner() != pendingOwner || d.hub.pendingOwner() != pendingOwner) {
            revert PendingOwnerMismatch(d.registry.pendingOwner(), d.hub.pendingOwner(), pendingOwner);
        }
        if (
            address(d.evidence.registry()) != address(d.registry)
                || address(d.stateEngine.registry()) != address(d.registry)
                || address(d.stateEngine.evidence()) != address(d.evidence) || d.hub.registry() != address(d.registry)
                || d.hub.evidence() != address(d.evidence) || d.hub.stateEngine() != address(d.stateEngine)
        ) revert WiringMismatch();
    }

    /// @dev The only place that knows constructor signatures. Update here if they change.
    ///      Order matters: the engine constructor reverts unless `evidence.registry() == registry`.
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

    function _writePendingManifest(Deployment memory d, address deployer, address pendingOwner) internal {
        string memory contracts = "contracts";
        _serializeContract(contracts, "ArkRegistry", address(d.registry));
        _serializeContract(contracts, "ArkEvidence", address(d.evidence));
        _serializeContract(contracts, "ArkStateEngine", address(d.stateEngine));
        contracts = _serializeContract(contracts, "ArkHub", address(d.hub));

        string memory owners = "owners";
        vm.serializeAddress(owners, "registry", deployer);
        vm.serializeAddress(owners, "hub", deployer);
        owners = vm.serializeAddress(owners, "pendingOwner", pendingOwner);

        string memory root = "manifest";
        vm.serializeUint(root, "manifestVersion", 2);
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

    function _log(Deployment memory d, address deployer, address pendingOwner) internal pure {
        console2.log("deployer       ", deployer);
        console2.log("owner          ", deployer);
        console2.log("pending owner  ", pendingOwner);
        console2.log("ArkRegistry    ", address(d.registry));
        console2.log("ArkEvidence    ", address(d.evidence));
        console2.log("ArkStateEngine ", address(d.stateEngine));
        console2.log("ArkHub         ", address(d.hub));
    }
}
