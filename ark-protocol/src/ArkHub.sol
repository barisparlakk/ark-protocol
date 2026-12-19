// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkHub} from "./interfaces/IArkHub.sol";

/// @title ArkHub
/// @notice Protocol directory: the canonical place clients look up module addresses.
/// @dev The hub holds no protocol state and has no privileges over the modules. Each module has
///      its own administration (the registry has its own owner), so the deployer is expected to
///      give the hub and the registry the same owner. Ownership transfer is two-step.
contract ArkHub is IArkHub {
    uint256 public constant PROTOCOL_VERSION = 1;

    address public owner;
    address public pendingOwner;
    address public registry;
    address public evidence;
    address public stateEngine;

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized(msg.sender);
        _;
    }

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    function setModules(address registry_, address evidence_, address stateEngine_) external onlyOwner {
        if (registry_ == address(0) || evidence_ == address(0) || stateEngine_ == address(0)) {
            revert ZeroAddress();
        }
        emit ModuleUpdated("REGISTRY", registry, registry_);
        emit ModuleUpdated("EVIDENCE", evidence, evidence_);
        emit ModuleUpdated("STATE_ENGINE", stateEngine, stateEngine_);
        registry = registry_;
        evidence = evidence_;
        stateEngine = stateEngine_;
    }

    /// @notice Starts a two-step ownership transfer. Passing address(0) cancels a pending transfer.
    // address(0) intentionally cancels a pending transfer.
    // forge-lint: disable-next-item(missing-zero-check)
    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert Unauthorized(msg.sender);
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }
}
