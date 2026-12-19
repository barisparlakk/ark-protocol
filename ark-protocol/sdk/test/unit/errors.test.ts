import {
  BaseError,
  encodeErrorResult,
  type Address,
  type Hex,
} from 'viem';
import { describe, expect, it } from 'vitest';

import {
  ArkContractError,
  ProposalStatus,
  arkAbis,
  arkCombinedAbi,
  decodeArkError,
  formatArkError,
  isArkErrorName,
} from '../../src/index.js';

const SAMPLE_ADDR = '0x70997970C51812dc3A010C7d01b50e0d17dc79C8' as Address;
const SAMPLE_BYTES32 =
  '0x1111111111111111111111111111111111111111111111111111111111111111' as Hex;
const SAMPLE_BYTES32_B =
  '0x2222222222222222222222222222222222222222222222222222222222222222' as Hex;

function syntheticArgForType(type: string, index: number): unknown {
  switch (type) {
    case 'address':
      return SAMPLE_ADDR;
    case 'bytes32':
      return index % 2 === 0 ? SAMPLE_BYTES32 : SAMPLE_BYTES32_B;
    case 'uint8':
      return ProposalStatus.Pending;
    case 'uint16':
      return 6000;
    case 'uint64':
      return 1_797_678_120n + BigInt(index);
    case 'uint256':
      return 100n + BigInt(index);
    default:
      throw new Error(`Unhandled ABI error input type: ${type}`);
  }
}

type CombinedAbiError = Extract<(typeof arkCombinedAbi)[number], { readonly type: 'error' }>;

describe('custom error decoding', () => {
  it('decodes every single error declared across all four frozen ABI files', () => {
    const uniqueErrors = new Map<string, CombinedAbiError>();
    for (const abi of Object.values(arkAbis)) {
      for (const item of abi) {
        if (item.type === 'error' && !uniqueErrors.has(item.name)) {
          uniqueErrors.set(item.name, item as CombinedAbiError);
        }
      }
    }

    expect(uniqueErrors.size).toBe(48);

    for (const [name, abiError] of uniqueErrors) {
      const encodedArgs = abiError.inputs.map((input, idx) =>
        syntheticArgForType(input.type, idx),
      );

      const data = encodeErrorResult({
        abi: arkCombinedAbi,
        errorName: name as never,
        args: encodedArgs as never,
      });

      const decoded = decodeArkError(data);
      expect(decoded, `Failed to decode ${name}`).not.toBeNull();
      expect(decoded?.name).toBe(name);
      expect(decoded?.message.length).toBeGreaterThan(10);
      expect(decoded?.data).toBe(data);

      // Every ABI input name must be present in decoded.args.
      for (let i = 0; i < abiError.inputs.length; i++) {
        const inputName = abiError.inputs[i]?.name;
        expect(inputName).toBeTruthy();
        expect((decoded?.args as Record<string, unknown>)[inputName!]).toEqual(encodedArgs[i]);
      }

      expect(formatArkError(decoded!)).toContain(name);
    }
  });

  it('decodes InsufficientQuorum from nested viem BaseError and ArkContractError', () => {
    const data = encodeErrorResult({
      abi: arkCombinedAbi,
      errorName: 'InsufficientQuorum',
      args: [1n, 2n],
    });

    const rpcCause = Object.assign(new BaseError('execution reverted'), { data });
    const outer = new BaseError('contract call failed', { cause: rpcCause });

    const decoded = decodeArkError(outer);
    expect(isArkErrorName(decoded, 'InsufficientQuorum')).toBe(true);
    if (isArkErrorName(decoded, 'InsufficientQuorum')) {
      expect(decoded.args).toEqual({ agreeing: 1n, required: 2n });
      expect(decoded.message).toContain('1');
      expect(decoded.message).toContain('2');
    }

    const wrapped = new ArkContractError(decoded!);
    expect(decodeArkError(wrapped)).toEqual(decoded);
    expect(wrapped.errorName).toBe('InsufficientQuorum');
  });

  it('decodes errors already parsed by viem into { data: { errorName, args } }', () => {
    const viemDecodedLike = {
      cause: {
        data: {
          errorName: 'InvalidProposalStatus',
          args: [SAMPLE_BYTES32, ProposalStatus.Challenged],
        },
      },
    };

    const decoded = decodeArkError(viemDecodedLike);
    expect(isArkErrorName(decoded, 'InvalidProposalStatus')).toBe(true);
    if (isArkErrorName(decoded, 'InvalidProposalStatus')) {
      expect(decoded.args.proposalId).toBe(SAMPLE_BYTES32);
      expect(decoded.args.status).toBe(ProposalStatus.Challenged);
      expect(decoded.message).toContain('Challenged');
    }
  });

  it('returns null for unknown selectors and non-contract errors', () => {
    expect(decodeArkError('0xdeadbeef')).toBeNull();
    expect(decodeArkError(new Error('network timeout'))).toBeNull();
    expect(decodeArkError(null)).toBeNull();
    expect(decodeArkError(undefined)).toBeNull();
  });
});
