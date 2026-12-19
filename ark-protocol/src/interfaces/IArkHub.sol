// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IArkHub
/// @notice Protocol directory. Points clients at the current module addresses.
interface IArkHub {
    event ModuleUpdated(bytes32 indexed module, address indexed previous, address indexed current);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error Unauthorized(address caller);
    error ZeroAddress();

    function PROTOCOL_VERSION() external view returns (uint256);
    function owner() external view returns (address);
    function pendingOwner() external view returns (address);
    function registry() external view returns (address);
    function evidence() external view returns (address);
    function stateEngine() external view returns (address);

    function setModules(address registry_, address evidence_, address stateEngine_) external;
    function transferOwnership(address newOwner) external;
    function acceptOwnership() external;
}
