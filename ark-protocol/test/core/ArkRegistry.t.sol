// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ArkTestBase} from "./ArkTestBase.sol";
import {ArkHub} from "../../src/ArkHub.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {IArkHub} from "../../src/interfaces/IArkHub.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {ApproveVerifier} from "../mocks/MockVerifiers.sol";

contract ArkRegistryTest is ArkTestBase {
    // ------------------------------------------------------------- ownership

    function test_ownership_twoStep() public {
        address next = makeAddr("next");
        vm.expectEmit(address(registry));
        emit IArkRegistry.OwnershipTransferStarted(owner, next);
        registry.transferOwnership(next);
        assertEq(registry.owner(), owner);
        assertEq(registry.pendingOwner(), next);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.acceptOwnership();

        vm.expectEmit(address(registry));
        emit IArkRegistry.OwnershipTransferred(owner, next);
        vm.prank(next);
        registry.acceptOwnership();
        assertEq(registry.owner(), next);
        assertEq(registry.pendingOwner(), address(0));

        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, owner));
        registry.transferOwnership(owner);
    }

    function test_ownership_cancelWithZero() public {
        registry.transferOwnership(stranger);
        registry.transferOwnership(address(0));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.acceptOwnership();
    }

    function test_constructor_rejectsZeroOwner() public {
        vm.expectRevert(IArkRegistry.ZeroAddress.selector);
        new ArkRegistry(address(0));
    }

    // -------------------------------------------------------- access control

    function test_onlyOwner_registerSchema() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.registerSchema(keccak256("S2"), _states(), UNKNOWN);
    }

    function test_onlyOwner_registerPolicy() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.registerPolicy(keccak256("P2"), _config(2, 2, 6_000));
    }

    function test_onlyCreator_configureSource() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.configureSource(subject, SOURCE_A, signerD, true);
        // The registry owner has no power over a subject either.
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, owner));
        registry.configureSource(subject, SOURCE_A, signerD, true);
    }

    function test_onlyCreator_setSubjectActive() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.setSubjectActive(subject, false);
    }

    function test_onlyCreator_migrateSubjectPolicy() public {
        IArkRegistry.PolicyConfig memory config = _config(2, 2, 6_000);
        config.previousPolicyId = POLICY;
        registry.registerPolicy(keccak256("P_V2"), config);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.Unauthorized.selector, stranger));
        registry.migrateSubjectPolicy(subject, keccak256("P_V2"));
    }

    function test_unknownSubject_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SubjectNotFound.selector, bytes32(0)));
        registry.setSubjectActive(bytes32(0), false);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SubjectNotFound.selector, bytes32(uint256(1))));
        registry.configureSource(bytes32(uint256(1)), SOURCE_A, signerA, true);
    }

    // ---------------------------------------------------------------- schemas

    function test_registerSchema_storesStatesAndEmits() public {
        bytes32 schemaId = keccak256("S2");
        bytes32[] memory states = _states();
        vm.expectEmit(address(registry));
        emit IArkRegistry.SchemaRegistered(schemaId, HEALTHY, states);
        registry.registerSchema(schemaId, states, HEALTHY);

        IArkRegistry.Schema memory schema = registry.getSchema(schemaId);
        assertEq(schema.initialState, HEALTHY);
        assertEq(schema.stateCount, 3);
        assertTrue(schema.exists);
        assertEq(registry.getSchemaStates(schemaId), states);
        assertTrue(registry.isValidState(schemaId, OFFLINE));
        assertFalse(registry.isValidState(schemaId, keccak256("OTHER")));
    }

    function test_registerSchema_validation() public {
        bytes32[] memory states = _states();
        vm.expectRevert(IArkRegistry.InvalidSchema.selector);
        registry.registerSchema(bytes32(0), states, UNKNOWN);
        vm.expectRevert(IArkRegistry.InvalidSchema.selector);
        registry.registerSchema(keccak256("S2"), new bytes32[](0), UNKNOWN);
        vm.expectRevert(IArkRegistry.InvalidSchema.selector);
        registry.registerSchema(keccak256("S2"), states, keccak256("NOT_IN_SET"));
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SchemaAlreadyExists.selector, SCHEMA));
        registry.registerSchema(SCHEMA, states, UNKNOWN);

        bytes32[] memory dup = new bytes32[](2);
        dup[0] = UNKNOWN;
        dup[1] = UNKNOWN;
        vm.expectRevert(IArkRegistry.InvalidSchema.selector);
        registry.registerSchema(keccak256("S2"), dup, UNKNOWN);

        bytes32[] memory tooMany = new bytes32[](33);
        for (uint256 i; i < 33; ++i) {
            tooMany[i] = bytes32(i + 1);
        }
        vm.expectRevert(IArkRegistry.InvalidSchema.selector);
        registry.registerSchema(keccak256("S2"), tooMany, bytes32(uint256(1)));
    }

    function test_initialState_unknownSchemaReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SchemaNotFound.selector, keccak256("NOPE")));
        registry.initialState(keccak256("NOPE"));
    }

    // --------------------------------------------------------------- policies

    function test_registerPolicy_validation() public {
        bytes32 p = keccak256("P2");
        IArkRegistry.PolicyConfig memory c;

        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(bytes32(0), _config(2, 2, 6_000));
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.PolicyAlreadyExists.selector, POLICY));
        registry.registerPolicy(POLICY, _config(2, 2, 6_000));

        c = _config(2, 2, 6_000);
        c.schemaId = keccak256("NOPE");
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SchemaNotFound.selector, keccak256("NOPE")));
        registry.registerPolicy(p, c);

        _expectInvalidPolicy(p, _config(0, 0, 6_000)); // no participants
        _expectInvalidPolicy(p, _config(17, 2, 6_000)); // above MAX_SOURCES_PER_SUBJECT
        _expectInvalidPolicy(p, _config(2, 0, 6_000)); // no agreeing quorum
        _expectInvalidPolicy(p, _config(2, 3, 6_000)); // quorum above participants
        _expectInvalidPolicy(p, _config(2, 2, 5_000)); // not a strict majority
        _expectInvalidPolicy(p, _config(2, 2, 10_001));

        c = _config(2, 2, 6_000);
        c.evidenceTTL = 0;
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.evidenceTTL = uint32(30 days + 1);
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.challengePeriod = 0;
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.challengePeriod = 59; // below the 60 s minimum
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.challengePeriod = uint32(30 days + 1);
        c.evidenceTTL = uint32(30 days);
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.evidenceTTL = c.challengePeriod - 1; // evidence could not outlive the challenge window
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.minParticipationBps = 10_001;
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.resolutionTimeout = 0;
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.resolutionTimeout = 1;
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.resolutionTimeout = 59; // below the 60 s minimum
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.resolutionTimeout = uint32(30 days + 1);
        _expectInvalidPolicy(p, c);
        c = _config(2, 2, 6_000);
        c.verifier = makeAddr("eoa-verifier");
        _expectInvalidPolicy(p, c);

        c = _config(2, 2, 6_000);
        c.resolver = address(0);
        vm.expectRevert(IArkRegistry.ZeroAddress.selector);
        registry.registerPolicy(p, c);

        c = _config(2, 2, 6_000);
        c.verifier = address(new ApproveVerifier());
        registry.registerPolicy(p, c);
        assertEq(registry.getPolicy(p).verifier, c.verifier);
    }

    /// Boundaries: challengePeriod == 60, evidenceTTL == challengePeriod, resolutionTimeout == 60
    /// (and MAX_DURATION), and minParticipationBps == 10_000 are all accepted and stored.
    function test_registerPolicy_boundariesAccepted() public {
        IArkRegistry.PolicyConfig memory c = _config(2, 2, 6_000);
        c.challengePeriod = 60;
        c.evidenceTTL = 60;
        c.resolutionTimeout = 60;
        c.minParticipationBps = 10_000;
        registry.registerPolicy(keccak256("EDGE"), c);
        IArkRegistry.Policy memory stored = registry.getPolicy(keccak256("EDGE"));
        assertEq(stored.challengePeriod, 60);
        assertEq(stored.evidenceTTL, 60);
        assertEq(stored.resolutionTimeout, 60);
        assertEq(stored.minParticipationBps, 10_000);

        c.resolutionTimeout = uint32(30 days);
        registry.registerPolicy(keccak256("EDGE-MAX-RES"), c);
        assertEq(registry.getPolicy(keccak256("EDGE-MAX-RES")).resolutionTimeout, uint32(30 days));
    }

    function _expectInvalidPolicy(bytes32 policyId, IArkRegistry.PolicyConfig memory c) private {
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(policyId, c);
    }

    function test_policyLineage() public {
        IArkRegistry.Policy memory v1 = registry.getPolicy(POLICY);
        assertEq(v1.version, 1);
        assertEq(v1.familyId, POLICY);
        assertEq(v1.previousPolicyId, bytes32(0));

        bytes32 v2Id = keccak256("P_V2");
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.previousPolicyId = POLICY;

        IArkRegistry.Policy memory expected = IArkRegistry.Policy({
            schemaId: SCHEMA,
            familyId: POLICY,
            previousPolicyId: POLICY,
            version: 2,
            minParticipants: 3,
            minAgreeing: 2,
            minAgreementBps: 6_000,
            minParticipationBps: 0,
            evidenceTTL: TTL,
            challengePeriod: CHALLENGE,
            resolutionTimeout: RESOLUTION,
            verifier: address(0),
            resolver: resolver,
            exists: true
        });
        vm.expectEmit(address(registry));
        emit IArkRegistry.PolicyRegistered(v2Id, POLICY, SCHEMA, POLICY, 2, expected);
        registry.registerPolicy(v2Id, c);

        IArkRegistry.Policy memory v2 = registry.getPolicy(v2Id);
        assertEq(v2.version, 2);
        assertEq(v2.familyId, POLICY);
        assertEq(registry.policySuccessor(POLICY), v2Id);

        // A version can have only one successor: the family is a linear chain.
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.PolicyHasSuccessor.selector, POLICY, v2Id));
        registry.registerPolicy(keccak256("P_V2_FORK"), c);

        c.previousPolicyId = keccak256("MISSING");
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.PolicyNotFound.selector, keccak256("MISSING")));
        registry.registerPolicy(keccak256("P_X"), c);

        // Lineage cannot change schema.
        bytes32 otherSchema = keccak256("S2");
        registry.registerSchema(otherSchema, _states(), UNKNOWN);
        c.previousPolicyId = v2Id;
        c.schemaId = otherSchema;
        vm.expectRevert(IArkRegistry.InvalidPolicy.selector);
        registry.registerPolicy(keccak256("P_V3"), c);
    }

    // --------------------------------------------------------------- subjects

    function test_createSubject_derivedIdAndEvent() public {
        bytes32 salt = keccak256("another");
        bytes32 expectedId = keccak256(abi.encode(block.chainid, address(registry), creator, salt));
        assertEq(registry.computeSubjectId(creator, salt), expectedId);

        vm.expectEmit(address(registry));
        emit IArkRegistry.SubjectCreated(expectedId, creator, POLICY, SCHEMA, salt, keccak256("m"));
        vm.prank(creator);
        bytes32 id = registry.createSubject(salt, POLICY, keccak256("m"));
        assertEq(id, expectedId);

        IArkRegistry.Subject memory s = registry.getSubject(id);
        assertEq(s.creator, creator);
        assertEq(s.schemaId, SCHEMA);
        assertEq(s.policyId, POLICY);
        assertEq(s.createdAt, _now());
        assertTrue(s.active && s.exists);
    }

    /// Front-running a creator's salt yields a different id owned by the front-runner.
    function test_createSubject_cannotBeSquatted() public {
        bytes32 salt = keccak256("target");
        vm.prank(stranger);
        bytes32 squatted = registry.createSubject(salt, POLICY, bytes32(0));
        vm.prank(creator);
        bytes32 real = registry.createSubject(salt, POLICY, bytes32(0));
        assertTrue(squatted != real);
        assertEq(registry.getSubject(real).creator, creator);

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SubjectAlreadyExists.selector, real));
        registry.createSubject(salt, POLICY, bytes32(0));
    }

    function test_createSubject_unknownPolicy() public {
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.PolicyNotFound.selector, keccak256("NOPE")));
        registry.createSubject(SALT, keccak256("NOPE"), bytes32(0));
    }

    function test_setSubjectActive_emits() public {
        vm.expectEmit(address(registry));
        emit IArkRegistry.SubjectActiveSet(subject, false);
        vm.prank(creator);
        registry.setSubjectActive(subject, false);
        assertFalse(registry.getSubject(subject).active);
    }

    function test_migrateSubjectPolicy() public {
        bytes32 v2Id = keccak256("P_V2");
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.previousPolicyId = POLICY;
        registry.registerPolicy(v2Id, c);

        vm.expectEmit(address(registry));
        emit IArkRegistry.SubjectPolicyMigrated(subject, POLICY, v2Id);
        vm.prank(creator);
        registry.migrateSubjectPolicy(subject, v2Id);
        assertEq(registry.getSubject(subject).policyId, v2Id);

        // No downgrade.
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.InvalidMigration.selector, v2Id, POLICY));
        registry.migrateSubjectPolicy(subject, POLICY);

        // No cross-family move.
        bytes32 other = keccak256("OTHER_FAMILY");
        registry.registerPolicy(other, _config(2, 2, 6_000));
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.InvalidMigration.selector, v2Id, other));
        registry.migrateSubjectPolicy(subject, other);

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.PolicyNotFound.selector, keccak256("NOPE")));
        registry.migrateSubjectPolicy(subject, keccak256("NOPE"));
    }

    // ---------------------------------------------------------------- sources

    function test_configureSource_storesAndEmits() public {
        IArkRegistry.SourceInfo[] memory infos = registry.getSubjectSources(subject);
        assertEq(infos.length, 3);
        assertEq(infos[0].sourceId, SOURCE_A);
        assertEq(infos[2].signer, signerC);
        assertEq(registry.sourceOfSigner(subject, signerB), SOURCE_B);
        assertTrue(registry.isAuthorizedSource(subject, SOURCE_A, signerA));
        assertFalse(registry.isAuthorizedSource(subject, SOURCE_A, signerB));

        // Rotate A to D.
        vm.expectEmit(address(registry));
        emit IArkRegistry.SourceConfigured(subject, SOURCE_A, signerD, signerA, true, _now());
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_A, signerD, true);
        assertEq(registry.sourceOfSigner(subject, signerA), bytes32(0));
        assertEq(registry.sourceOfSigner(subject, signerD), SOURCE_A);
        assertEq(registry.getSubject(subject).sourceCount, 3);

        // Deactivate A: binding released.
        vm.prank(creator);
        registry.configureSource(subject, SOURCE_A, signerD, false);
        assertEq(registry.sourceOfSigner(subject, signerD), bytes32(0));
        assertFalse(registry.isAuthorizedSource(subject, SOURCE_A, signerD));
        IArkRegistry.Source memory src = registry.getSource(subject, SOURCE_A);
        assertFalse(src.active);
        assertTrue(src.exists);
    }

    /// One signer cannot stand behind two sources of the same subject.
    function test_configureSource_sameSignerTwoSourcesRejected() public {
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SignerAlreadyBound.selector, signerA, SOURCE_A));
        registry.configureSource(subject, keccak256("monitor-a-clone"), signerA, true);

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.SignerAlreadyBound.selector, signerA, SOURCE_A));
        registry.configureSource(subject, SOURCE_B, signerA, true);

        // Allowed once A no longer uses the signer.
        vm.startPrank(creator);
        registry.configureSource(subject, SOURCE_A, signerA, false);
        registry.configureSource(subject, SOURCE_B, signerA, true);
        vm.stopPrank();
        assertEq(registry.sourceOfSigner(subject, signerA), SOURCE_B);
    }

    function test_configureSource_validationAndCap() public {
        vm.startPrank(creator);
        vm.expectRevert(IArkRegistry.InvalidSource.selector);
        registry.configureSource(subject, bytes32(0), signerD, true);
        vm.expectRevert(IArkRegistry.ZeroAddress.selector);
        registry.configureSource(subject, keccak256("x"), address(0), true);

        for (uint256 i = 3; i < 16; ++i) {
            registry.configureSource(subject, bytes32(i + 100), vm.addr(i + 100), true);
        }
        vm.expectRevert(abi.encodeWithSelector(IArkRegistry.TooManySources.selector, 16));
        registry.configureSource(subject, bytes32(uint256(999)), vm.addr(999), true);
        // Existing sources remain configurable at the cap.
        registry.configureSource(subject, SOURCE_A, signerA, false);
        vm.stopPrank();
    }
}

contract ArkHubTest is ArkTestBase {
    ArkHub internal hub;

    function setUp() public override {
        super.setUp();
        hub = new ArkHub(owner);
    }

    function test_setModules() public {
        vm.expectEmit(address(hub));
        emit IArkHub.ModuleUpdated("REGISTRY", address(0), address(registry));
        hub.setModules(address(registry), address(evidence), address(engine));
        assertEq(hub.registry(), address(registry));
        assertEq(hub.evidence(), address(evidence));
        assertEq(hub.stateEngine(), address(engine));
        assertEq(hub.PROTOCOL_VERSION(), 1);

        vm.expectRevert(IArkHub.ZeroAddress.selector);
        hub.setModules(address(0), address(evidence), address(engine));

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkHub.Unauthorized.selector, stranger));
        hub.setModules(address(registry), address(evidence), address(engine));
    }

    function test_ownership_twoStep() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IArkHub.Unauthorized.selector, stranger));
        hub.transferOwnership(stranger);

        hub.transferOwnership(stranger);
        assertEq(hub.owner(), owner);
        vm.prank(stranger);
        hub.acceptOwnership();
        assertEq(hub.owner(), stranger);
        assertEq(hub.pendingOwner(), address(0));
    }

    function test_constructor_rejectsZeroOwner() public {
        vm.expectRevert(IArkHub.ZeroAddress.selector);
        new ArkHub(address(0));
    }
}
