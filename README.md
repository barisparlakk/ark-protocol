# ARK Protocol

**Evidence becomes state.**

ARK is an evidence-based state protocol on Monad. Independent sources sign what they observe (EIP-712), a policy weighs their reports by quorum, a proposed state change opens a challenge window, and when the window closes the new state is final on-chain with a version number any contract can read in one call. No token, no single oracle.

API health monitoring ("is `production-api` up or down?") is the first demo use case, not the protocol's limit.

- Live site: https://ark-protocol.vercel.app
- Network: Monad Testnet (chain id 10143)

All code lives in [`ark-protocol/`](./ark-protocol); paths below are relative to it.

## Deployed on Monad Testnet

| Contract | Address |
|---|---|
| ArkHub | [`0xa852f00304C995Fe2C9a18Ce872FeAD8b9D1E9eB`](https://testnet.monadvision.com/address/0xa852f00304C995Fe2C9a18Ce872FeAD8b9D1E9eB) |
| ArkRegistry | [`0x44a270143B64936A5cd14624E0F3aE03cFc2d341`](https://testnet.monadvision.com/address/0x44a270143B64936A5cd14624E0F3aE03cFc2d341) |
| ArkEvidence | [`0xD2e8cc58ea45AF00966f814E8c8357695B246c7d`](https://testnet.monadvision.com/address/0xD2e8cc58ea45AF00966f814E8c8357695B246c7d) |
| ArkStateEngine | [`0x003fE8c8Ae2db8b51ABa00C392B6D120a9616bdC`](https://testnet.monadvision.com/address/0x003fE8c8Ae2db8b51ABa00C392B6D120a9616bdC) |

The demo schema, policy and the `production-api` subject (three monitor signers, a separate resolver) are registered on these contracts. The deployed bytecode is the frozen ABI v1 build; the pass-3 security fixes on this branch (same ABI) are not redeployed yet.

## How it works

1. **Evidence.** Each source signs `Evidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce)` with EIP-712 (domain `ARK Protocol`, version `1`, verifying contract `ArkEvidence`). Anyone can relay the signature; the contract checks the signer is an authorized source for the subject.
2. **Policy.** `ArkStateEngine.proposeTransition` aggregates the latest live evidence of every active source (dissenting reports included) against the policy: minimum participants, minimum agreeing sources, agreement ratio and participation share. A proposal without quorum reverts.
3. **Challenge.** A proposal opens a challenge window. The subject creator or an active source can challenge; a resolver set in the policy (who can never challenge) upholds or dismisses within a bounded time, so a subject cannot be frozen forever.
4. **Finalize.** After the window, `finalize` re-checks the evidence and writes the new state with an incremented version. Consumers read it via `ArkStateEngine.getState`.

## Repository layout

| Path | What |
|---|---|
| `src/` | Solidity contracts (`ArkHub`, `ArkRegistry`, `ArkEvidence`, `ArkStateEngine`) |
| `test/` | Foundry unit, fuzz, invariant and gas tests (157 passing) |
| `security/` | Three internal review passes and PoC / regression suites |
| `abi/` | Frozen ABI v1 JSON exports |
| `sdk/` | `@ark-protocol/sdk` (TypeScript, viem): reads, writes, EIP-712 signing, error decoding, log-only timeline |
| `examples/` | End-to-end API health example on a local Anvil node |
| `script/` | Foundry deploy and demo scripts |
| `apps/web/` | Landing site (Vite, React, three.js), English and Turkish |
| `docs/` | Interfaces, storage layout, threat model, deployment |

## Run it

Requirements: Foundry, Node.js 20+, pnpm.

```bash
# contracts
cd ark-protocol
forge build
forge test --summary

# SDK + local end-to-end demo (starts and stops its own Anvil)
pnpm install
pnpm -r build
pnpm -r test
pnpm --filter examples start

# website
cd apps/web && pnpm install && pnpm dev
```

## Status and limits

- Testnet only, not audited. The security reviews in `security/` are internal.
- Monitor reports in the demo are simulated; signature verification, proposal and finalization are real contract calls.
- Raw evidence payloads live off-chain; only their hash is committed.
- Schema and policy registration are owner-controlled in v1.
- Never commit private keys or `.env` files.
