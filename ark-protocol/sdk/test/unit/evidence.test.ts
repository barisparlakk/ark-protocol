import {
  encodeAbiParameters,
  hashTypedData,
  keccak256,
  recoverTypedDataAddress,
  toBytes,
  type Address,
  type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { describe, expect, it, vi } from 'vitest';

import {
  ARK_EIP712_DOMAIN_NAME,
  ARK_EIP712_DOMAIN_VERSION,
  ArkEvidenceValidationError,
  EVIDENCE_TYPEHASH,
  EVIDENCE_TYPES,
  MAX_UINT64,
  buildEvidenceTypedData,
  buildEvidenceTypedDataSync,
  computeEvidenceId,
  computeEvidenceIdFromDigest,
  createDefaultEip712Domain,
  hashEvidenceTypedData,
  normalizeSignatureV,
  resolveEip712Domain,
  signEvidence,
  type AnyPublicClient,
  type EvidenceInput,
} from '../../src/index.js';

// Well-known Anvil default account 1 private key (local test fixture only).
const TEST_PRIVATE_KEY =
  '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d' as const;
const VERIFYING_CONTRACT = '0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512' as Address;

const SAMPLE_EVIDENCE: EvidenceInput = {
  subjectId: keccak256(toBytes('subject-1')),
  sourceId: keccak256(toBytes('monitor-1')),
  evidenceHash: keccak256(toBytes('payload-1')),
  outcome: keccak256(toBytes('OFFLINE')),
  observedAt: 1_797_678_000n,
  validUntil: 1_797_678_300n,
  nonce: 1_797_678_000n,
};

describe('evidence EIP-712 helpers', () => {
  it('computes the exact EIP-712 typehash from ArkEvidence.sol', () => {
    const expected = keccak256(
      toBytes(
        'Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)',
      ),
    );
    expect(EVIDENCE_TYPEHASH).toBe(expected);
  });

  it('builds typed data from eip712Domain() when available on the contract', async () => {
    const mockPublicClient = {
      readContract: vi
        .fn()
        .mockResolvedValue([
          '0x0f',
          'ARK Protocol',
          '1',
          31337n,
          VERIFYING_CONTRACT,
          '0x0000000000000000000000000000000000000000000000000000000000000000',
          [],
        ]),
      getChainId: vi.fn().mockResolvedValue(31337),
    } as unknown as AnyPublicClient;

    const typedData = await buildEvidenceTypedData({
      publicClient: mockPublicClient,
      evidenceAddress: VERIFYING_CONTRACT,
      evidence: SAMPLE_EVIDENCE,
    });

    expect(typedData.domain).toEqual({
      name: ARK_EIP712_DOMAIN_NAME,
      version: ARK_EIP712_DOMAIN_VERSION,
      chainId: 31337n,
      verifyingContract: VERIFYING_CONTRACT,
    });
    expect(typedData.primaryType).toBe('Evidence');
    expect(typedData.types).toEqual(EVIDENCE_TYPES);
    expect(typedData.message.nonce).toBe(1_797_678_000n);
  });

  it('falls back to documented domain constants when eip712Domain() reverts', async () => {
    const mockPublicClient = {
      readContract: vi.fn().mockRejectedValue(new Error('execution reverted')),
      getChainId: vi.fn().mockResolvedValue(10143),
    } as unknown as AnyPublicClient;

    const domain = await resolveEip712Domain({
      publicClient: mockPublicClient,
      evidenceAddress: VERIFYING_CONTRACT,
    });

    expect(domain).toEqual({
      name: 'ARK Protocol',
      version: '1',
      chainId: 10143n,
      verifyingContract: VERIFYING_CONTRACT,
    });
  });

  it('signs evidence, recovers the exact signer, and derives evidenceId = keccak256(abi.encode(digest, signer))', async () => {
    const account = privateKeyToAccount(TEST_PRIVATE_KEY);
    const domain = createDefaultEip712Domain(31337n, VERIFYING_CONTRACT);

    const signed = await signEvidence(account, { domain, evidence: SAMPLE_EVIDENCE });

    expect(signed.signer).toBe(account.address);
    expect(signed.signature.length).toBe(132); // 0x + 65 bytes

    const vByte = Number.parseInt(signed.signature.slice(130, 132), 16);
    expect(vByte === 27 || vByte === 28).toBe(true);

    const recovered = await recoverTypedDataAddress({
      domain: signed.typedData.domain,
      types: signed.typedData.types,
      primaryType: signed.typedData.primaryType,
      message: signed.typedData.message,
      signature: signed.signature,
    });
    expect(recovered).toBe(account.address);

    const expectedDigest = hashTypedData(signed.typedData);
    expect(signed.digest).toBe(expectedDigest);
    expect(hashEvidenceTypedData(signed.typedData)).toBe(expectedDigest);

    const expectedId = keccak256(
      encodeAbiParameters(
        [{ type: 'bytes32' }, { type: 'address' }],
        [expectedDigest, account.address],
      ),
    );
    expect(signed.evidenceId).toBe(expectedId);
    expect(computeEvidenceId({ domain, evidence: SAMPLE_EVIDENCE, signer: account.address })).toBe(
      expectedId,
    );
    expect(computeEvidenceIdFromDigest(expectedDigest, account.address)).toBe(expectedId);
  });

  it('rejects nonce > uint64 max and negative values client-side', async () => {
    const domain = createDefaultEip712Domain(31337n, VERIFYING_CONTRACT);
    const account = privateKeyToAccount(TEST_PRIVATE_KEY);

    expect(() =>
      buildEvidenceTypedDataSync(domain, { ...SAMPLE_EVIDENCE, nonce: MAX_UINT64 + 1n }),
    ).toThrow(ArkEvidenceValidationError);

    expect(() =>
      buildEvidenceTypedDataSync(domain, { ...SAMPLE_EVIDENCE, nonce: -1n }),
    ).toThrow(ArkEvidenceValidationError);

    expect(() =>
      buildEvidenceTypedDataSync(domain, { ...SAMPLE_EVIDENCE, observedAt: MAX_UINT64 + 1n }),
    ).toThrow(ArkEvidenceValidationError);

    expect(() =>
      buildEvidenceTypedDataSync(domain, { ...SAMPLE_EVIDENCE, validUntil: 12.5 }),
    ).toThrow(ArkEvidenceValidationError);

    await expect(
      signEvidence(account, {
        domain,
        evidence: { ...SAMPLE_EVIDENCE, nonce: MAX_UINT64 + 1n },
      }),
    ).rejects.toThrow(/NonceOutOfRange/);

    // MAX_UINT64 itself is allowed.
    const edgeTyped = buildEvidenceTypedDataSync(domain, {
      ...SAMPLE_EVIDENCE,
      nonce: MAX_UINT64,
    });
    expect(edgeTyped.message.nonce).toBe(MAX_UINT64);
  });

  it('normalizes legacy v in {0, 1} to {27, 28} and rejects invalid signature lengths/v', () => {
    const body = '11'.repeat(64);
    expect(normalizeSignatureV(`0x${body}00` as Hex)).toBe(`0x${body}1b`);
    expect(normalizeSignatureV(`0x${body}01` as Hex)).toBe(`0x${body}1c`);
    expect(normalizeSignatureV(`0x${body}1b` as Hex)).toBe(`0x${body}1b`);
    expect(normalizeSignatureV(`0x${body}1c` as Hex)).toBe(`0x${body}1c`);

    expect(() => normalizeSignatureV(`0x${body}1a` as Hex)).toThrow(ArkEvidenceValidationError);
    expect(() => normalizeSignatureV(`0x${body}` as Hex)).toThrow(ArkEvidenceValidationError);
  });
});
