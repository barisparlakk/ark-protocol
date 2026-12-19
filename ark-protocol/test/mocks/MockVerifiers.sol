// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IArkVerifier} from "../../src/interfaces/IArkVerifier.sol";

contract ApproveVerifier is IArkVerifier {
    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

/// @notice Approves only proposals whose evidence set matches what it expects.
contract EvidenceCountVerifier is IArkVerifier {
    uint256 public immutable expectedCount;

    constructor(uint256 expectedCount_) {
        expectedCount = expectedCount_;
    }

    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata evidenceIds) external view returns (bool) {
        return evidenceIds.length == expectedCount;
    }
}

/// @notice Approves while `approve` is set; lets a test change its answer between propose and finalize.
contract ToggleVerifier is IArkVerifier {
    bool public approve = true;

    function setApprove(bool approve_) external {
        approve = approve_;
    }

    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata) external view returns (bool) {
        return approve;
    }
}

contract RejectVerifier is IArkVerifier {
    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata) external pure returns (bool) {
        return false;
    }
}

contract RevertVerifier {
    error Nope();

    fallback() external {
        revert Nope();
    }
}

/// @notice Returns a 32-byte word that is not a valid ABI bool.
contract NonBoolVerifier {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 32)
        }
    }
}

/// @notice Returns a valid `true` word followed by extra data.
contract LongReturnVerifier {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 64)
        }
    }
}

/// @notice Returns nothing.
contract EmptyReturnVerifier {
    fallback() external {}
}

/// @notice Burns all forwarded gas.
contract GasBurnerVerifier {
    fallback() external {
        assembly {
            for {} 1 {} {}
        }
    }
}

/// @notice Returns `true` followed by a large blob, to check the caller does not copy it.
contract ReturnBombVerifier {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 20000)
        }
    }
}

/// @notice Burns roughly `burn` gas, then approves. Used to probe gas starvation.
contract GasHungryApprover {
    uint256 public immutable burn;

    constructor(uint256 burn_) {
        burn = burn_;
    }

    fallback() external {
        uint256 target = burn;
        uint256 start = gasleft();
        while (start - gasleft() < target) {}
        assembly {
            mstore(0, 1)
            return(0, 32)
        }
    }
}
