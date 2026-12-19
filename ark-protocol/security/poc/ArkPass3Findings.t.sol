// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Security review pass 3: remaining open/residual PoC on ABI v1.
// Each test PASSES WHILE THE BEHAVIOR IS PRESENT.
// Pass-3 non-breaking fixes resolved P3-01 (dormant proposal grace cap + permissionless expiry of
// blocked proposals past challengeDeadline), P3-02 (paused challenge clock across single and
// chained challenges), P3-03 (resolutionTimeout >= 60), and P3-04 (idempotent submitEvidence
// across validUntil and TTL-shortening migration); their inverted regression tests live in
// ArkPass3Regression.t.sol.
// What remains here is P3-01b: the residual minority lapse-timing window inside
// `[challengeDeadline, expiresAt]` when `minParticipationBps * minAgreementBps <= 50_000_000`
// AND no stakeholder or keeper calls `expireProposal` while the proposal is blocked (and honest
// sources allow their reports to lapse before re-attesting). See docs/interfaces.md for policy
// configuration and keeper guidance, and ArkPass3Regression.t.sol for the `expireProposal` fix.
// Finding ids (P3-xx) refer to security/review-pass3.md.
// Run from ark-protocol/: FOUNDRY_TEST=security/poc forge test -vvv

import {ArkPass2Base} from "./ArkPass2Base.sol";
import {IArkRegistry} from "../../src/interfaces/IArkRegistry.sol";
import {IArkStateEngine} from "../../src/interfaces/IArkStateEngine.sol";

contract ArkPass3FindingsTest is ArkPass2Base {
    // ----------------------------------------------------------------- P3-01b

    /// P3-01 (residual minority lapse-timing variant): when `minParticipationBps * minAgreementBps
    /// <= 50_000_000` (here 60% * 60% = 36% <= 50%), `evidenceTTL <= 1 hours`, and nobody calls
    /// `expireProposal` at `challengeDeadline` while honest dissent blocks the proposal, a
    /// colluding minority (2 of 5) can still wait inside `[challengeDeadline, expiresAt]` for a
    /// 1-second lapse in two honest sources' evidence and finalize. Mitigated operationally by
    /// calling `expireProposal` once blocked (see `ArkPass3RegressionTest`) and by configuring
    /// policies with `minParticipationBps * minAgreementBps > 50_000_000`.
    function test_P3_01b_minorityFinalizesDuringHonestEvidenceLapse() public {
        IArkRegistry.PolicyConfig memory c = _config(3, 2, 6_000);
        c.minParticipationBps = 6_000; // requires 3 of 5 active sources
        bytes32 s = _subjectWithPolicy(keccak256("P3-01B-POLICY"), c, keccak256("p3-01b"));
        _addDE(s);

        // All 5 report HEALTHY and finalize HEALTHY.
        _submitFor(s, keyA, SOURCE_A, HEALTHY);
        _submitFor(s, keyB, SOURCE_B, HEALTHY);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);
        bytes32 p0 = engine.proposeTransition(s, HEALTHY);
        _skip(CHALLENGE);
        engine.finalize(p0);

        // Right after transition: colluding A & B report OFFLINE, honest C reports HEALTHY; D & E
        // have not reported yet. 3/5 = 60% participation, 2/3 = 66.66% agreement -> proposal passes.
        _skip(1);
        uint64 tPropose = _now();
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);
        bytes32 attack = engine.proposeTransition(s, OFFLINE);

        // D and E report HEALTHY 1 second later (validUntil = tPropose + 1 + VALIDITY = tPropose + 91).
        _skip(1);
        _submitFor(s, keyD, SOURCE_D, HEALTHY);
        _submitFor(s, keyE, SOURCE_E, HEALTHY);

        // At challengeDeadline (tPropose + 60), honest dissent blocks the proposal.
        _warp(_proposal(attack).challengeDeadline);
        vm.expectRevert(abi.encodeWithSelector(IArkStateEngine.InsufficientAgreement.selector, 2, 5, 6_000));
        engine.finalize(attack);

        // Colluders A & B refresh OFFLINE and C refreshes HEALTHY at tPropose + 90.
        _warp(tPropose + VALIDITY);
        _submitFor(s, keyA, SOURCE_A, OFFLINE);
        _submitFor(s, keyB, SOURCE_B, OFFLINE);
        _submitFor(s, keyC, SOURCE_C, HEALTHY);

        // 1 second after D & E's reports lapse (tPropose + 92 <= expiresAt = tPropose + 180),
        // before D & E's next heartbeat lands, the 2-of-5 minority finalizes OFFLINE if nobody
        // called `expireProposal(attack)` while it was blocked.
        _warp(tPropose + VALIDITY + 2);
        assertLe(_now(), _proposal(attack).expiresAt);
        engine.finalize(attack);
        assertEq(engine.getState(s).currentState, OFFLINE);
    }
}
