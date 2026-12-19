// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Fixed parameters of the API health demo, shared by SetupDemo and DemoScenario.
/// @dev Every id is keccak256 of the string next to it.
library ApiHealthDemo {
    // Schema: API_HEALTH_V1.
    bytes32 internal constant SCHEMA_ID = keccak256("API_HEALTH_V1");
    bytes32 internal constant UNKNOWN = keccak256("UNKNOWN");
    bytes32 internal constant HEALTHY = keccak256("HEALTHY");
    bytes32 internal constant DEGRADED = keccak256("DEGRADED");
    bytes32 internal constant OFFLINE = keccak256("OFFLINE");

    // Policy: immutable. A changed policy is registered under a new id (…/v2) with
    // previousPolicyId = POLICY_ID and the subject is migrated; it is never edited in place.
    bytes32 internal constant POLICY_ID = keccak256("API_HEALTH_V1/policy/v1");
    uint16 internal constant MIN_PARTICIPANTS = 2;
    uint16 internal constant MIN_AGREEING = 2;
    // Accepted iff agreeing * 10_000 >= participants * bps. 2 of 3 agreeing is 6_666 bps, so 6_000
    // passes it with margin; 1 of 2 (5_000) fails, and the registry requires bps > 5_000 anyway.
    uint16 internal constant MIN_AGREEMENT_BPS = 6_000;
    uint32 internal constant EVIDENCE_TTL = 300; // seconds; also the finalization window after the challenge period
    uint32 internal constant CHALLENGE_PERIOD = 120; // seconds
    uint32 internal constant RESOLUTION_TIMEOUT = 3_600; // seconds the resolver has once a proposal is challenged

    // Subject: subjectId = registry.computeSubjectId(creator, SUBJECT_SALT), returned by createSubject.
    string internal constant SUBJECT_SALT_PREIMAGE = "ark-demo/api-health/status-api";
    bytes32 internal constant SUBJECT_SALT = keccak256("ark-demo/api-health/status-api");
    bytes32 internal constant SUBJECT_METADATA_HASH =
        keccak256("ark-demo: public status API health, monitored by three independent probes");
    bytes32 internal constant SOURCE_1 = keccak256("monitor-1");
    bytes32 internal constant SOURCE_2 = keccak256("monitor-2");
    bytes32 internal constant SOURCE_3 = keccak256("monitor-3");

    function sourceIds() internal pure returns (bytes32[3] memory) {
        return [SOURCE_1, SOURCE_2, SOURCE_3];
    }

    function sourceNames() internal pure returns (string[3] memory) {
        return ["monitor-1", "monitor-2", "monitor-3"];
    }
}
