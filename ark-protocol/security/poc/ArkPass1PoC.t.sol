// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// Security review pass 1 proof-of-concept tests.
// Pinned to commit 3cf767b. Each test PASSES while the issue it demonstrates is present;
// once the issue is fixed the test is expected to fail or stop compiling.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {Test} from "forge-std/Test.sol";
import {ArkRegistry} from "../../src/ArkRegistry.sol";
import {ArkEvidence} from "../../src/ArkEvidence.sol";
import {ArkStateEngine} from "../../src/ArkStateEngine.sol";
import {IArkVerifier} from "../../src/interfaces/IArkVerifier.sol";

/// @dev Verifier that burns gas on a real check and fails OPEN when that check runs out of gas.
contract ExpensiveCheck {
    function check() external view returns (bool) {
        uint256 acc;
        // Roughly 110k gas of work, then reject.
        for (uint256 i; i < 400; ++i) {
            unchecked {
                acc += uint256(keccak256(abi.encode(i, acc, gasleft())));
            }
        }
        return acc == 0; // effectively always false
    }
}

contract FailOpenVerifier is IArkVerifier {
    ExpensiveCheck public immutable inner;

    constructor() {
        inner = new ExpensiveCheck();
    }

    function verify(bytes32, bytes32, bytes32) external view returns (bool) {
        try inner.check() returns (bool r) {
            return r;
        } catch {
            return true; // unsafe default
        }
    }
}

/// @dev Verifier that returns `true` followed by a large blob of returndata.
contract ReturnBombVerifier {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 160000)
        }
    }
}

contract TrueVerifier is IArkVerifier {
    function verify(bytes32, bytes32, bytes32) external pure returns (bool) {
        return true;
    }
}

/// @dev Integration helper that submits evidence and proposes atomically.
contract SubmitAndPropose {
    struct Signed {
        bytes32 sourceId;
        bytes32 evidenceHash;
        bytes32 outcome;
        uint64 observedAt;
        uint64 validUntil;
        uint256 nonce;
        bytes sig;
    }

    function run(ArkEvidence ev, ArkStateEngine engine, bytes32 subjectId, bytes32 toState, Signed[] calldata items)
        external
        returns (bytes32)
    {
        bytes32[] memory ids = new bytes32[](items.length);
        for (uint256 i; i < items.length; ++i) {
            Signed calldata s = items[i];
            ids[i] = ev.submitEvidence(
                subjectId, s.sourceId, s.evidenceHash, s.outcome, s.observedAt, s.validUntil, s.nonce, s.sig
            );
        }
        return engine.proposeTransition(subjectId, toState, ids);
    }
}

interface IVmEip712 {
    function eip712HashTypedData(string calldata jsonData) external pure returns (bytes32);
}

contract ArkPass1PoC is Test {
    ArkRegistry internal registry;
    ArkEvidence internal evidence;
    ArkStateEngine internal engine;

    address internal owner = makeAddr("registryOwner");
    address internal creator = makeAddr("subjectCreator");
    address internal resolver = makeAddr("resolver");
    address internal attacker = makeAddr("attacker");

    uint256 internal keyA = 0xA11CE;
    uint256 internal keyB = 0xB0B;
    uint256 internal keyC = 0xC0C;
    uint256 internal keyD = 0xD0D;
    uint256 internal keyE = 0xE0E;

    bytes32 internal constant SCHEMA = keccak256("API_HEALTH_V1");
    bytes32 internal constant POLICY = keccak256("TWO_SOURCE_POLICY");
    bytes32 internal constant SUBJECT = keccak256("production-api");
    bytes32 internal constant UNKNOWN = keccak256("UNKNOWN");
    bytes32 internal constant HEALTHY = keccak256("HEALTHY");
    bytes32 internal constant OFFLINE = keccak256("OFFLINE");
    bytes32 internal constant SOURCE_A = keccak256("monitor-a");
    bytes32 internal constant SOURCE_B = keccak256("monitor-b");
    bytes32 internal constant SOURCE_C = keccak256("monitor-c");
    bytes32 internal constant SOURCE_D = keccak256("monitor-d");
    bytes32 internal constant SOURCE_E = keccak256("monitor-e");

    uint32 internal constant TTL = 120;
    uint32 internal constant CHALLENGE = 30;

    function setUp() public {
        vm.warp(1_000);
        registry = new ArkRegistry(owner);
        bytes32[] memory states = new bytes32[](3);
        states[0] = UNKNOWN;
        states[1] = HEALTHY;
        states[2] = OFFLINE;
        vm.startPrank(owner);
        registry.registerSchema(SCHEMA, states, UNKNOWN);
        registry.registerPolicy(POLICY, SCHEMA, 2, 2, 10_000, TTL, CHALLENGE, address(0), resolver);
        vm.stopPrank();

        vm.startPrank(creator);
        registry.createSubject(SUBJECT, SCHEMA, POLICY, keccak256("metadata"));
        registry.configureSource(SUBJECT, SOURCE_A, vm.addr(keyA), true);
        registry.configureSource(SUBJECT, SOURCE_B, vm.addr(keyB), true);
        vm.stopPrank();

        evidence = new ArkEvidence(address(registry));
        engine = new ArkStateEngine(address(registry), address(evidence));
    }

    // ---------------------------------------------------------------- helpers

    function _sign(uint256 key, bytes32 subjectId, bytes32 sourceId, bytes32 outcome, bytes32 h, uint256 nonce)
        internal
        view
        returns (bytes memory sig, uint64 observedAt, uint64 validUntil)
    {
        observedAt = uint64(block.timestamp);
        validUntil = uint64(block.timestamp + 90);
        bytes32 digest = evidence.evidenceDigest(subjectId, sourceId, h, outcome, observedAt, validUntil, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        sig = abi.encodePacked(r, s, v);
    }

    function _submit(uint256 key, bytes32 subjectId, bytes32 sourceId, bytes32 outcome, bytes32 h)
        internal
        returns (bytes32)
    {
        uint256 nonce = evidence.nonces(vm.addr(key));
        (bytes memory sig, uint64 o, uint64 u) = _sign(key, subjectId, sourceId, outcome, h, nonce);
        return evidence.submitEvidence(subjectId, sourceId, h, outcome, o, u, nonce, sig);
    }

    function _ids(bytes32 a, bytes32 b) internal pure returns (bytes32[] memory ids) {
        ids = new bytes32[](2);
        ids[0] = a;
        ids[1] = b;
    }

    function _status(bytes32 proposalId) internal view returns (ArkStateEngine.ProposalStatus status) {
        (,,,,,,,, status,) = engine.proposals(proposalId);
    }

    function _deadline(bytes32 proposalId) internal view returns (uint64 deadline) {
        (,,,,,,, deadline,,) = engine.proposals(proposalId);
    }

    // --------------------------------------------------------------- findings

    /// H-04: subjectId is caller-chosen and first-come; a front-runner becomes the creator.
    function test_H04_subjectIdSquatting() public {
        bytes32 wanted = keccak256("victim-api");
        // Attacker copies the victim's pending createSubject calldata and lands first.
        vm.prank(attacker);
        registry.createSubject(wanted, SCHEMA, POLICY, keccak256("victim-metadata"));

        vm.prank(creator);
        vm.expectRevert(ArkRegistry.AlreadyExists.selector);
        registry.createSubject(wanted, SCHEMA, POLICY, keccak256("victim-metadata"));

        // The attacker controls the source set of the victim's well-known subjectId.
        vm.prank(attacker);
        registry.configureSource(wanted, SOURCE_A, vm.addr(keyE), true);
        assertEq(registry.getSubject(wanted).creator, attacker);
        assertTrue(registry.isAuthorizedSource(wanted, SOURCE_A, vm.addr(keyE)));
    }

    /// M-09: one signer key registered under several sourceIds satisfies a "two source" quorum alone.
    function test_M09_oneSignerManySourceIds() public {
        vm.prank(creator);
        registry.configureSource(SUBJECT, SOURCE_C, vm.addr(keyA), true); // same key as SOURCE_A

        bytes32 e1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, keccak256("a"));
        bytes32 e2 = _submit(keyA, SUBJECT, SOURCE_C, OFFLINE, keccak256("c"));
        bytes32 p = engine.proposeTransition(SUBJECT, OFFLINE, _ids(e1, e2));
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p);
        assertEq(engine.getState(SUBJECT).currentState, OFFLINE);
    }

    /// H-01: agreement is measured over the proposer-chosen set, so dissenting evidence is simply omitted.
    function test_H01_cherryPickDefeatsMinAgreementBps() public {
        bytes32 policy60 = keccak256("FIVE_SOURCE_60PCT");
        bytes32 subject5 = keccak256("five-source-api");
        vm.prank(owner);
        registry.registerPolicy(policy60, SCHEMA, 2, 2, 6_000, TTL, CHALLENGE, address(0), resolver);
        vm.startPrank(creator);
        registry.createSubject(subject5, SCHEMA, policy60, bytes32(0));
        registry.configureSource(subject5, SOURCE_A, vm.addr(keyA), true);
        registry.configureSource(subject5, SOURCE_B, vm.addr(keyB), true);
        registry.configureSource(subject5, SOURCE_C, vm.addr(keyC), true);
        registry.configureSource(subject5, SOURCE_D, vm.addr(keyD), true);
        registry.configureSource(subject5, SOURCE_E, vm.addr(keyE), true);
        vm.stopPrank();

        // 2 of 5 sources say OFFLINE (40%), 3 of 5 say HEALTHY (60%).
        bytes32 o1 = _submit(keyA, subject5, SOURCE_A, OFFLINE, "a");
        bytes32 o2 = _submit(keyB, subject5, SOURCE_B, OFFLINE, "b");
        bytes32 h1 = _submit(keyC, subject5, SOURCE_C, HEALTHY, "c");
        bytes32 h2 = _submit(keyD, subject5, SOURCE_D, HEALTHY, "d");
        bytes32 h3 = _submit(keyE, subject5, SOURCE_E, HEALTHY, "e");

        // Honest full set is rejected for OFFLINE ...
        bytes32[] memory all = new bytes32[](5);
        (all[0], all[1], all[2], all[3], all[4]) = (o1, o2, h1, h2, h3);
        vm.expectRevert(ArkStateEngine.InsufficientQuorum.selector);
        engine.proposeTransition(subject5, OFFLINE, all);

        // ... but the 40% minority passes the 60% agreement rule by omitting the majority.
        bytes32 minority = engine.proposeTransition(subject5, OFFLINE, _ids(o1, o2));
        // The majority can propose too; both proposals are Pending for the same version: a finalize race.
        bytes32 majority = engine.proposeTransition(subject5, HEALTHY, _ids(h1, h2));

        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(minority); // whoever calls finalize first wins
        assertEq(engine.getState(subject5).currentState, OFFLINE);

        vm.expectRevert(ArkStateEngine.StaleSubjectVersion.selector);
        engine.finalize(majority);
        // The losing proposal is never cleaned up and stays Pending forever.
        assertEq(uint8(_status(majority)), uint8(ArkStateEngine.ProposalStatus.Pending));
    }

    /// C-01: free, unlimited challenges plus a full window reset on "upheld" freeze a subject indefinitely.
    function test_C01_freeChallengeLoopAndResolverLiveness() public {
        bytes32 e1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, SUBJECT, SOURCE_B, OFFLINE, "b");
        bytes32 p = engine.proposeTransition(SUBJECT, OFFLINE, _ids(e1, e2));

        for (uint256 round; round < 20; ++round) {
            vm.warp(_deadline(p) - 1); // griefer waits until the last second each round
            vm.prank(attacker);
            engine.challenge(p, keccak256(abi.encode("spam", round)));
            vm.prank(resolver);
            engine.resolveDispute(p, true); // proposal is legitimate, yet the window restarts
        }
        vm.warp(_deadline(p) - 1);
        vm.prank(attacker);
        engine.challenge(p, "final");

        // Resolver goes silent: no timeout, the proposal is stuck in Challenged forever.
        vm.warp(block.timestamp + 365 days);
        vm.expectRevert(ArkStateEngine.InvalidProposal.selector);
        engine.finalize(p);
        assertEq(uint8(_status(p)), uint8(ArkStateEngine.ProposalStatus.Challenged));
        assertEq(engine.getState(SUBJECT).version, 0);
    }

    /// H-02: evidence is never consumed nor bound to a subject version; older evidence reverts a newer state.
    /// Also shows evidence expiry is not rechecked in finalize.
    function test_H02_staleEvidenceRollsBackNewerState() public {
        // t=1000: OFFLINE observed by A and B (validUntil = 1090).
        bytes32 o1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, "a-offline");
        bytes32 o2 = _submit(keyB, SUBJECT, SOURCE_B, OFFLINE, "b-offline");
        bytes32 p1 = engine.proposeTransition(SUBJECT, OFFLINE, _ids(o1, o2));
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p1); // v1 OFFLINE

        // t=1030: both sources now observe HEALTHY.
        bytes32 h1 = _submit(keyA, SUBJECT, SOURCE_A, HEALTHY, "a-healthy");
        bytes32 h2 = _submit(keyB, SUBJECT, SOURCE_B, HEALTHY, "b-healthy");
        bytes32 p2 = engine.proposeTransition(SUBJECT, HEALTHY, _ids(h1, h2));
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p2); // v2 HEALTHY, t=1060

        // t=1060: the t=1000 OFFLINE evidence is re-used to roll the subject back.
        bytes32 p3 = engine.proposeTransition(SUBJECT, OFFLINE, _ids(o1, o2));
        vm.warp(block.timestamp + CHALLENGE); // t=1090
        vm.warp(block.timestamp + 5); // t=1095, past the evidence validUntil of 1090
        engine.finalize(p3);

        ArkStateEngine.StateRecord memory s = engine.getState(SUBJECT);
        assertEq(s.currentState, OFFLINE);
        assertEq(s.version, 3);
        assertGt(block.timestamp, evidence.getEvidence(o1).validUntil);
    }

    /// H-02b: after a challenge reset a proposal finalizes long after all of its evidence expired.
    function test_H02b_finalizeLongAfterEvidenceExpiry() public {
        bytes32 e1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, SUBJECT, SOURCE_B, OFFLINE, "b");
        bytes32 p = engine.proposeTransition(SUBJECT, OFFLINE, _ids(e1, e2));
        vm.prank(attacker);
        engine.challenge(p, "slow");
        vm.warp(block.timestamp + 30 days);
        vm.prank(resolver);
        engine.resolveDispute(p, true);
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p);
        assertEq(engine.getState(SUBJECT).currentState, OFFLINE);
        // Finalized roughly 30 days after the evidence's validUntil.
        assertGt(block.timestamp, uint256(evidence.getEvidence(e1).validUntil) + 29 days);
    }

    /// H-03: revoking or rotating a source does not invalidate evidence it already submitted.
    function test_H03_revokedAndRotatedSourceEvidenceStillCounts() public {
        bytes32 e1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, SUBJECT, SOURCE_B, OFFLINE, "b");

        // Creator learns both keys were compromised: deactivates A, rotates B.
        vm.startPrank(creator);
        registry.configureSource(SUBJECT, SOURCE_A, vm.addr(keyA), false);
        registry.configureSource(SUBJECT, SOURCE_B, vm.addr(keyC), true);
        vm.stopPrank();
        assertFalse(registry.isAuthorizedSource(SUBJECT, SOURCE_A, vm.addr(keyA)));
        assertFalse(registry.isAuthorizedSource(SUBJECT, SOURCE_B, vm.addr(keyB)));

        bytes32 p = engine.proposeTransition(SUBJECT, OFFLINE, _ids(e1, e2));
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p);
        assertEq(engine.getState(SUBJECT).currentState, OFFLINE);
    }

    /// M-01: challengePeriod = 0 is accepted; propose and finalize land in one block and nobody can challenge.
    function test_M01_zeroChallengePeriod() public {
        bytes32 instant = keccak256("INSTANT");
        bytes32 subject0 = keccak256("instant-api");
        vm.prank(owner);
        registry.registerPolicy(instant, SCHEMA, 2, 2, 10_000, TTL, 0, address(0), resolver);
        vm.startPrank(creator);
        registry.createSubject(subject0, SCHEMA, instant, bytes32(0));
        registry.configureSource(subject0, SOURCE_A, vm.addr(keyA), true);
        registry.configureSource(subject0, SOURCE_B, vm.addr(keyB), true);
        vm.stopPrank();

        bytes32 e1 = _submit(keyA, subject0, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, subject0, SOURCE_B, OFFLINE, "b");
        bytes32 p = engine.proposeTransition(subject0, OFFLINE, _ids(e1, e2));
        vm.expectRevert(ArkStateEngine.ChallengeWindowClosed.selector);
        engine.challenge(p, "too late");
        engine.finalize(p); // same block
        assertEq(engine.getState(subject0).currentState, OFFLINE);
    }

    /// M-02: per-signer global sequential nonce. A signer's pre-signed queue for one subject is stalled
    /// when another subject's creator deactivates theirs; a superseding re-sign of the same nonce can be raced.
    function test_M02_nonceHeadOfLineBlockingAcrossSubjects() public {
        bytes32 other = keccak256("other-api");
        address otherCreator = makeAddr("otherCreator");
        vm.startPrank(otherCreator);
        registry.createSubject(other, SCHEMA, POLICY, bytes32(0));
        registry.configureSource(other, SOURCE_A, vm.addr(keyA), true);
        vm.stopPrank();

        // Signer A pre-signs nonce 0 for `other` and nonce 1 for SUBJECT.
        (bytes memory sig0, uint64 o0, uint64 u0) = _sign(keyA, other, SOURCE_A, HEALTHY, "x", 0);
        (bytes memory sig1, uint64 o1, uint64 u1) = _sign(keyA, SUBJECT, SOURCE_A, OFFLINE, "y", 1);

        // The unrelated creator deactivates their subject; nonce 0 can never land.
        vm.prank(otherCreator);
        registry.setSubjectActive(other, false);
        vm.expectRevert(ArkEvidence.InvalidEvidence.selector);
        evidence.submitEvidence(other, SOURCE_A, "x", HEALTHY, o0, u0, 0, sig0);

        // So signer A's pre-signed nonce-1 evidence for SUBJECT is stuck behind it.
        vm.expectRevert(ArkEvidence.Replay.selector);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "y", OFFLINE, o1, u1, 1, sig1);

        // Recovery needs the signer back online to sign and land a real (not no-op) filler record at
        // nonce 0 for some active subject; there is no cancel/skip primitive.
        (bytes memory filler, uint64 oF, uint64 uF) = _sign(keyA, SUBJECT, SOURCE_A, HEALTHY, "filler", 0);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "filler", HEALTHY, oF, uF, 0, filler);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "y", OFFLINE, o1, u1, 1, sig1);
    }

    function test_M02b_sameNonceResignIsRaceable() public {
        // Signer B signs HEALTHY at nonce 0, then observes an outage and re-signs nonce 0 as OFFLINE.
        (bytes memory oldSig, uint64 o, uint64 u) = _sign(keyB, SUBJECT, SOURCE_B, HEALTHY, "old", 0);
        (bytes memory newSig,,) = _sign(keyB, SUBJECT, SOURCE_B, OFFLINE, "new", 0);
        // Any holder of the superseded signature lands it first.
        vm.prank(attacker);
        evidence.submitEvidence(SUBJECT, SOURCE_B, "old", HEALTHY, o, u, 0, oldSig);
        vm.expectRevert(ArkEvidence.Replay.selector);
        evidence.submitEvidence(SUBJECT, SOURCE_B, "new", OFFLINE, o, u, 0, newSig);
    }

    /// M-03: copying one signed evidence item from the mempool reverts an atomic submit-and-propose bundle.
    function test_M03_evidenceFrontRunBreaksAtomicBundle() public {
        SubmitAndPropose bundler = new SubmitAndPropose();
        SubmitAndPropose.Signed[] memory items = new SubmitAndPropose.Signed[](2);
        uint256 n;
        (bytes memory s1, uint64 o, uint64 u) = _sign(keyA, SUBJECT, SOURCE_A, OFFLINE, "a", 0);
        items[0] = SubmitAndPropose.Signed(SOURCE_A, "a", OFFLINE, o, u, 0, s1);
        (bytes memory s2,,) = _sign(keyB, SUBJECT, SOURCE_B, OFFLINE, "b", n);
        items[1] = SubmitAndPropose.Signed(SOURCE_B, "b", OFFLINE, o, u, n, s2);

        // Front-runner submits just the first item with the same calldata.
        vm.prank(attacker);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "a", OFFLINE, o, u, 0, s1);

        vm.expectRevert(ArkEvidence.Replay.selector);
        bundler.run(evidence, engine, SUBJECT, OFFLINE, items);
    }

    /// M-04: finalize ignores subject deactivation; a "paused" subject still transitions.
    function test_M04_finalizeIgnoresInactiveSubject() public {
        bytes32 e1 = _submit(keyA, SUBJECT, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, SUBJECT, SOURCE_B, OFFLINE, "b");
        bytes32 p = engine.proposeTransition(SUBJECT, OFFLINE, _ids(e1, e2));
        vm.prank(creator);
        registry.setSubjectActive(SUBJECT, false);
        vm.warp(block.timestamp + CHALLENGE);
        engine.finalize(p);
        assertEq(engine.getState(SUBJECT).currentState, OFFLINE);
        assertFalse(registry.getSubject(SUBJECT).active);
    }

    /// L-01: a policy whose verifier has no code can never pass (empty returndata); registry accepts it.
    function test_L01_eoaVerifierBricksPolicy() public {
        bytes32 eoaPolicy = keccak256("EOA_VERIFIER");
        bytes32 subjectX = keccak256("eoa-verifier-api");
        vm.prank(owner);
        registry.registerPolicy(eoaPolicy, SCHEMA, 2, 2, 10_000, TTL, CHALLENGE, makeAddr("eoa"), resolver);
        vm.startPrank(creator);
        registry.createSubject(subjectX, SCHEMA, eoaPolicy, bytes32(0));
        registry.configureSource(subjectX, SOURCE_A, vm.addr(keyA), true);
        registry.configureSource(subjectX, SOURCE_B, vm.addr(keyB), true);
        vm.stopPrank();
        bytes32 e1 = _submit(keyA, subjectX, SOURCE_A, OFFLINE, "a");
        bytes32 e2 = _submit(keyB, subjectX, SOURCE_B, OFFLINE, "b");
        vm.expectRevert(ArkStateEngine.InvalidEvidence.selector);
        engine.proposeTransition(subjectX, OFFLINE, _ids(e1, e2));
    }

    /// L-02: minEvidence > 32 is accepted but unsatisfiable (proposeTransition caps the set at 32).
    function test_L02_unsatisfiablePolicyAccepted() public {
        vm.prank(owner);
        registry.registerPolicy(keccak256("MIN33"), SCHEMA, 33, 1, 10_000, TTL, CHALLENGE, address(0), resolver);
        assertEq(registry.getPolicy(keccak256("MIN33")).minEvidence, 33);
    }

    /// I-01: 63/64 gas starvation is not exploitable for a fail-open verifier that BURNS its forwarded gas
    /// (inner call runs out of gas): it is rejected at every outer gas limit, because the engine is left
    /// with ~1/64 and cannot pay for the proposal's storage writes. A verifier that fails open cheaply
    /// (e.g. on a gasleft() check) returns unused gas and is NOT covered by this test.
    function test_I01_verifierGasStarvationFailsClosed() public {
        FailOpenVerifier fo = new FailOpenVerifier();
        // Sanity: the verifier really does fail open when starved, and rejects with the full 150k budget.
        assertTrue(fo.verify{gas: 60_000}(0, 0, 0));
        assertFalse(fo.verify{gas: 150_000}(0, 0, 0));

        (bytes32 subjectV, bytes32 e1, bytes32 e2) = _subjectWithVerifier(address(fo), "fo");
        bytes memory callData = abi.encodeCall(ArkStateEngine.proposeTransition, (subjectV, OFFLINE, _ids(e1, e2)));
        uint256 successes;
        for (uint256 g = 60_000; g <= 1_500_000; g += 2_500) {
            (bool ok,) = address(engine).call{gas: g}(callData);
            if (ok) ++successes;
        }
        assertEq(successes, 0);
    }

    /// Low: a verifier can return a large blob with a leading `true`; the engine copies it all into memory.
    function test_L03_verifierReturnBombGasCost() public {
        (bytes32 sOk, bytes32 a1, bytes32 a2) = _subjectWithVerifier(address(new TrueVerifier()), "ok");
        (bytes32 sBomb, bytes32 b1, bytes32 b2) = _subjectWithVerifier(address(new ReturnBombVerifier()), "bomb");

        uint256 g0 = gasleft();
        engine.proposeTransition(sOk, OFFLINE, _ids(a1, a2));
        uint256 normalGas = g0 - gasleft();

        g0 = gasleft();
        engine.proposeTransition(sBomb, OFFLINE, _ids(b1, b2));
        uint256 bombGas = g0 - gasleft();

        emit log_named_uint("proposeTransition gas, plain verifier", normalGas);
        emit log_named_uint("proposeTransition gas, return-bomb verifier", bombGas);
        assertGt(bombGas, normalGas + 100_000);
    }

    /// Info: signatures with v in {0,1} are accepted as well as {27,28}; replay is still blocked by digest/nonce.
    function test_I02_vNormalisationNoReplay() public {
        (bytes memory sig, uint64 o, uint64 u) = _sign(keyA, SUBJECT, SOURCE_A, OFFLINE, "a", 0);
        bytes memory alt = bytes.concat(sig);
        alt[64] = bytes1(uint8(sig[64]) - 27);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "a", OFFLINE, o, u, 0, alt);
        vm.expectRevert(ArkEvidence.Replay.selector);
        evidence.submitEvidence(SUBJECT, SOURCE_A, "a", OFFLINE, o, u, 0, sig);
    }

    /// Info: the on-chain digest matches an independent EIP-712 typed-data hash (Foundry cheatcode).
    function test_I03_eip712DigestMatchesStandard() public view {
        string memory json = string.concat(
            '{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},',
            '{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],',
            '"Evidence":[{"name":"subjectId","type":"bytes32"},{"name":"sourceId","type":"bytes32"},',
            '{"name":"evidenceHash","type":"bytes32"},{"name":"outcome","type":"bytes32"},',
            '{"name":"observedAt","type":"uint64"},{"name":"validUntil","type":"uint64"},',
            '{"name":"nonce","type":"uint256"}]},"primaryType":"Evidence",',
            '"domain":{"name":"ARK Protocol","version":"1","chainId":',
            vm.toString(block.chainid),
            ',"verifyingContract":"',
            vm.toString(address(evidence)),
            '"},"message":{"subjectId":"',
            vm.toString(SUBJECT),
            '","sourceId":"',
            vm.toString(SOURCE_A),
            '","evidenceHash":"',
            vm.toString(keccak256("payload")),
            '","outcome":"',
            vm.toString(OFFLINE),
            '","observedAt":1000,"validUntil":1090,"nonce":7}}'
        );
        bytes32 expected = IVmEip712(address(vm)).eip712HashTypedData(json);
        bytes32 actual = evidence.evidenceDigest(SUBJECT, SOURCE_A, keccak256("payload"), OFFLINE, 1000, 1090, 7);
        assertEq(actual, expected);
    }

    function _subjectWithVerifier(address verifier, bytes32 tag) internal returns (bytes32 s, bytes32 e1, bytes32 e2) {
        bytes32 policyId = keccak256(abi.encode("VERIFIER_POLICY", tag));
        s = keccak256(abi.encode("verifier-subject", tag));
        vm.prank(owner);
        registry.registerPolicy(policyId, SCHEMA, 2, 2, 10_000, TTL, CHALLENGE, verifier, resolver);
        vm.startPrank(creator);
        registry.createSubject(s, SCHEMA, policyId, bytes32(0));
        registry.configureSource(s, SOURCE_A, vm.addr(keyA), true);
        registry.configureSource(s, SOURCE_B, vm.addr(keyB), true);
        vm.stopPrank();
        e1 = _submit(keyA, s, SOURCE_A, OFFLINE, tag);
        e2 = _submit(keyB, s, SOURCE_B, OFFLINE, tag);
    }
}
