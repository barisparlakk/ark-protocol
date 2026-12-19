// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal protocol directory. Module changes are owner-controlled.
contract ArkHub {
    address public owner;
    uint256 public constant PROTOCOL_VERSION = 1;

    address public registry;
    address public evidence;
    address public stateEngine;

    event ModuleUpdated(bytes32 indexed module, address indexed previous, address indexed current);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error Unauthorized();
    error ZeroAddress();

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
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

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }
}
