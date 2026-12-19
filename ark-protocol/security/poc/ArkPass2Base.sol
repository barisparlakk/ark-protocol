// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Shared fixture for the pass-2 security PoCs (ABI v1 candidate, base 4dba7fb).
// Reuses the core test fixture so the PoCs exercise the same deployment as the core suite.

import {ArkTestBase} from "../../test/core/ArkTestBase.sol";
import {IArkVerifier} from "../../src/interfaces/IArkVerifier.sol";

/// @dev Fails OPEN cheaply when starved of gas. Pass-1 I-01 left this case as a hypothesis.
contract CheapFailOpenVerifier is IArkVerifier {
    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata) external view returns (bool) {
        if (gasleft() < 100_000) return true; // unsafe default under starvation
        return false;
    }
}

/// @dev Returns `true` followed by ~160 KB, the payload used for the pass-1 L-03 measurement.
contract BigReturnBombVerifier {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 160000)
        }
    }
}

/// @dev Returns `false` with exactly 32 bytes; the cheapest rejection, used as a gas baseline.
contract FalseVerifier is IArkVerifier {
    function verify(bytes32, bytes32, bytes32, bytes32, bytes32[] calldata) external pure returns (bool) {
        return false;
    }
}

/// @dev Approves only one target state: proves the verifier sees what is being proposed.
contract TargetVerifier is IArkVerifier {
    bytes32 public immutable allowed;

    constructor(bytes32 allowed_) {
        allowed = allowed_;
    }

    function verify(bytes32, bytes32, bytes32, bytes32 toState, bytes32[] calldata) external view returns (bool) {
        return toState == allowed;
    }
}

abstract contract ArkPass2Base is ArkTestBase {
    bytes32 internal constant SOURCE_D = keccak256("monitor-d");
    bytes32 internal constant SOURCE_E = keccak256("monitor-e");
    bytes32 internal constant REASON = keccak256("counter-evidence");
    uint256 internal keyE = 0xE1E1E;
    address internal signerE;

    function setUp() public virtual override {
        super.setUp();
        signerE = vm.addr(keyE);
    }

    /// @dev Adds monitors D and E to `subjectId` and moves past their `activeSince`.
    function _addDE(bytes32 subjectId) internal {
        vm.startPrank(creator);
        registry.configureSource(subjectId, SOURCE_D, signerD, true);
        registry.configureSource(subjectId, SOURCE_E, signerE, true);
        vm.stopPrank();
        _skip(1);
    }

    /// @dev Signs evidence for `subjectId` at the next nonce of `key`, without submitting it.
    function _presign(uint256 key, bytes32 subjectId, bytes32 sourceId, bytes32 outcome, uint64 validFor, uint256 nonce)
        internal
        view
        returns (bytes32 h, uint64 observedAt, uint64 validUntil, bytes memory sig)
    {
        observedAt = _now();
        validUntil = observedAt + validFor;
        h = keccak256(abi.encode("presigned", subjectId, sourceId, nonce));
        sig = _signEvidence(key, subjectId, sourceId, h, outcome, observedAt, validUntil, nonce);
    }
}
