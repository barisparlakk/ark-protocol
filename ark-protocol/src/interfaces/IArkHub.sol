// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IArkHub {
    function PROTOCOL_VERSION() external view returns (uint256);
    function registry() external view returns (address);
    function evidence() external view returns (address);
    function stateEngine() external view returns (address);
}
