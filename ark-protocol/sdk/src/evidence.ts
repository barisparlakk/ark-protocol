import {
  encodeAbiParameters,
  getAddress,
  hashTypedData,
  keccak256,
  toBytes,
  type Address,
  type Hex,
  type LocalAccount,
} from 'viem';

import { arkEvidenceAbi } from './abi/ArkEvidence.js';
import type {
  AnyPublicClient,
  AnyWalletClient,
  ArkEip712Domain,
  EvidenceInput,
  EvidenceMessage,
  Uint64Input,
} from './types.js';

export const ARK_EIP712_DOMAIN_NAME = 'ARK Protocol' as const;
export const ARK_EIP712_DOMAIN_VERSION = '1' as const;
export const MAX_UINT64 = 18_446_744_073_709_551_615n;

export const EVIDENCE_PRIMARY_TYPE = 'Evidence' as const;

export const EVIDENCE_TYPES = {
  Evidence: [
    { name: 'subjectId', type: 'bytes32' },
    { name: 'sourceId', type: 'bytes32' },
    { name: 'evidenceHash', type: 'bytes32' },
    { name: 'outcome', type: 'bytes32' },
    { name: 'observedAt', type: 'uint64' },
    { name: 'validUntil', type: 'uint64' },
    { name: 'nonce', type: 'uint256' },
  ],
} as const;

export const EVIDENCE_TYPEHASH: Hex = keccak256(
  toBytes(
    'Evidence(bytes32 subjectId,bytes32 sourceId,bytes32 evidenceHash,bytes32 outcome,uint64 observedAt,uint64 validUntil,uint256 nonce)',
  ),
);

const BYTES32_RE = /^0x[0-9a-fA-F]{64}$/;
const SIG65_RE = /^0x[0-9a-fA-F]{130}$/;

export class ArkEvidenceValidationError extends Error {
  readonly field: string;

  constructor(field: string, message: string) {
    super(message);
    this.name = 'ArkEvidenceValidationError';
    this.field = field;
  }
}

export interface EvidenceTypedData {
  readonly domain: ArkEip712Domain;
  readonly types: typeof EVIDENCE_TYPES;
  readonly primaryType: typeof EVIDENCE_PRIMARY_TYPE;
  readonly message: EvidenceMessage;
}

export interface SignedEvidence {
  readonly signature: Hex;
  readonly digest: Hex;
  readonly evidenceId: Hex;
  readonly signer: Address;
  readonly typedData: EvidenceTypedData;
  readonly evidence: EvidenceMessage;
}

export type BuildEvidenceTypedDataParams =
  | {
      readonly domain: ArkEip712Domain;
      readonly evidence: EvidenceInput;
    }
  | {
      readonly publicClient: AnyPublicClient;
      readonly evidenceAddress: Address;
      readonly evidence: EvidenceInput;
      readonly chainId?: bigint | number;
    };

export type ComputeEvidenceIdParams =
  | {
      readonly typedData: EvidenceTypedData;
      readonly signer: Address;
    }
  | {
      readonly domain: ArkEip712Domain;
      readonly evidence: EvidenceInput;
      readonly signer: Address;
    };

export type EvidenceSigner = Pick<LocalAccount, 'address' | 'signTypedData'> | AnyWalletClient;

export type SignEvidenceParams = EvidenceTypedData | BuildEvidenceTypedDataParams;

export function validateUint64(value: Uint64Input, field: string): bigint {
  let normalized: bigint;
  if (typeof value === 'number') {
    if (!Number.isSafeInteger(value)) {
      throw new ArkEvidenceValidationError(
        field,
        `${field} must be a safe integer (use bigint for values above Number.MAX_SAFE_INTEGER).`,
      );
    }
    normalized = BigInt(value);
  } else if (typeof value === 'bigint') {
    normalized = value;
  } else {
    throw new ArkEvidenceValidationError(field, `${field} must be a bigint or safe integer.`);
  }

  if (normalized < 0n || normalized > MAX_UINT64) {
    const suffix = field === 'nonce' ? ' (NonceOutOfRange)' : '';
    throw new ArkEvidenceValidationError(
      field,
      `${field} ${normalized.toString()} is out of uint64 range [0, ${MAX_UINT64.toString()}]${suffix}.`,
    );
  }
  return normalized;
}

function validateBytes32(value: Hex, field: string): Hex {
  if (typeof value !== 'string' || !BYTES32_RE.test(value)) {
    throw new ArkEvidenceValidationError(
      field,
      `${field} must be a 32-byte 0x-prefixed hex string.`,
    );
  }
  return value;
}

export function normalizeEvidenceMessage(input: EvidenceInput): EvidenceMessage {
  return {
    subjectId: validateBytes32(input.subjectId, 'subjectId'),
    sourceId: validateBytes32(input.sourceId, 'sourceId'),
    evidenceHash: validateBytes32(input.evidenceHash, 'evidenceHash'),
    outcome: validateBytes32(input.outcome, 'outcome'),
    observedAt: validateUint64(input.observedAt, 'observedAt'),
    validUntil: validateUint64(input.validUntil, 'validUntil'),
    nonce: validateUint64(input.nonce, 'nonce'),
  };
}

export function createDefaultEip712Domain(
  chainId: bigint | number,
  verifyingContract: Address,
): ArkEip712Domain {
  return {
    name: ARK_EIP712_DOMAIN_NAME,
    version: ARK_EIP712_DOMAIN_VERSION,
    chainId: BigInt(chainId),
    verifyingContract: getAddress(verifyingContract),
  };
}

/**
 * Reads the EIP-712 domain from `ArkEvidence.eip712Domain()` (EIP-5267) when available,
 * falling back to the documented v1 domain constants (`name = "ARK Protocol"`, `version = "1"`).
 */
export async function resolveEip712Domain(params: {
  readonly publicClient: AnyPublicClient;
  readonly evidenceAddress: Address;
  readonly chainId?: bigint | number;
}): Promise<ArkEip712Domain> {
  const verifyingContract = getAddress(params.evidenceAddress);
  try {
    const [fieldsHex, name, version, chainId, contract] = await params.publicClient.readContract({
      address: verifyingContract,
      abi: arkEvidenceAbi,
      functionName: 'eip712Domain',
    });

    const fields = Number.parseInt(fieldsHex.slice(2), 16);
    const hasName = (fields & 0x01) !== 0;
    const hasVersion = (fields & 0x02) !== 0;
    const hasChainId = (fields & 0x04) !== 0;
    const hasVerifyingContract = (fields & 0x08) !== 0;

    return {
      name: hasName ? name : ARK_EIP712_DOMAIN_NAME,
      version: hasVersion ? version : ARK_EIP712_DOMAIN_VERSION,
      chainId: hasChainId
        ? chainId
        : params.chainId !== undefined
          ? BigInt(params.chainId)
          : BigInt(await params.publicClient.getChainId()),
      verifyingContract: hasVerifyingContract ? getAddress(contract) : verifyingContract,
    };
  } catch {
    const fallbackChainId =
      params.chainId !== undefined
        ? BigInt(params.chainId)
        : BigInt(await params.publicClient.getChainId());
    return createDefaultEip712Domain(fallbackChainId, verifyingContract);
  }
}

export function buildEvidenceTypedDataSync(
  domain: ArkEip712Domain,
  evidence: EvidenceInput,
): EvidenceTypedData {
  const message = normalizeEvidenceMessage(evidence);
  const normalizedDomain: ArkEip712Domain = {
    name: domain.name,
    version: domain.version,
    chainId: BigInt(domain.chainId),
    verifyingContract: getAddress(domain.verifyingContract),
  };

  return {
    domain: normalizedDomain,
    types: EVIDENCE_TYPES,
    primaryType: EVIDENCE_PRIMARY_TYPE,
    message,
  };
}

/**
 * Builds EIP-712 typed data for an ARK evidence payload.
 * When given `{ publicClient, evidenceAddress, evidence }`, reads `eip712Domain()` from the contract
 * and falls back to the documented v1 domain constants if unavailable.
 */
export async function buildEvidenceTypedData(
  params: BuildEvidenceTypedDataParams,
): Promise<EvidenceTypedData> {
  if ('domain' in params) {
    return buildEvidenceTypedDataSync(params.domain, params.evidence);
  }

  const domain = await resolveEip712Domain({
    publicClient: params.publicClient,
    evidenceAddress: params.evidenceAddress,
    chainId: params.chainId,
  });
  return buildEvidenceTypedDataSync(domain, params.evidence);
}

/**
 * Computes the EIP-712 digest matching `ArkEvidence.hashEvidence(...)`.
 */
export function hashEvidenceTypedData(typedData: EvidenceTypedData): Hex {
  // Enforce uint64 bounds even on caller-constructed typed data.
  normalizeEvidenceMessage(typedData.message);
  return hashTypedData({
    domain: {
      name: typedData.domain.name,
      version: typedData.domain.version,
      chainId: typedData.domain.chainId,
      verifyingContract: getAddress(typedData.domain.verifyingContract),
    },
    types: typedData.types,
    primaryType: typedData.primaryType,
    message: typedData.message,
  });
}

/**
 * Computes `evidenceId = keccak256(abi.encode(digest, signer))`, matching `ArkEvidence.sol`.
 */
export function computeEvidenceIdFromDigest(digest: Hex, signer: Address): Hex {
  validateBytes32(digest, 'digest');
  return keccak256(
    encodeAbiParameters(
      [{ type: 'bytes32' }, { type: 'address' }],
      [digest, getAddress(signer)],
    ),
  );
}

/**
 * Computes the exact on-chain `evidenceId` for an evidence payload and signer address.
 */
export function computeEvidenceId(params: ComputeEvidenceIdParams): Hex {
  const typedData =
    'typedData' in params
      ? params.typedData
      : buildEvidenceTypedDataSync(params.domain, params.evidence);
  const digest = hashEvidenceTypedData(typedData);
  return computeEvidenceIdFromDigest(digest, params.signer);
}

/**
 * Validates 65-byte signature length and normalizes recovery id `v` from `{0, 1}` to `{27, 28}`.
 */
export function normalizeSignatureV(signature: Hex): Hex {
  if (typeof signature !== 'string' || !SIG65_RE.test(signature)) {
    throw new ArkEvidenceValidationError(
      'signature',
      'Signature must be exactly 65 bytes (r || s || v).',
    );
  }
  const vByte = Number.parseInt(signature.slice(130, 132), 16);
  if (vByte === 27 || vByte === 28) {
    return signature;
  }
  if (vByte === 0 || vByte === 1) {
    const normalizedV = (vByte + 27).toString(16).padStart(2, '0');
    return `${signature.slice(0, 130)}${normalizedV}` as Hex;
  }
  throw new ArkEvidenceValidationError(
    'signature',
    `Unsupported signature recovery id v=${vByte}; expected 27 or 28.`,
  );
}

function isEvidenceTypedData(params: SignEvidenceParams): params is EvidenceTypedData {
  return 'primaryType' in params && 'types' in params && 'message' in params;
}

function isWalletClientSigner(signer: EvidenceSigner): signer is AnyWalletClient {
  return 'account' in signer && 'transport' in signer;
}

/**
 * Signs an ARK evidence payload using a viem LocalAccount or WalletClient.
 * Rejects nonces/timestamps outside uint64 before signing and normalizes `v` to `{27, 28}`.
 */
export async function signEvidence(
  account: EvidenceSigner,
  params: SignEvidenceParams,
): Promise<SignedEvidence> {
  const typedData = isEvidenceTypedData(params)
    ? buildEvidenceTypedDataSync(params.domain, params.message)
    : await buildEvidenceTypedData(params);

  let signerAddress: Address;
  let rawSignature: Hex;

  if (isWalletClientSigner(account)) {
    if (!account.account) {
      throw new ArkEvidenceValidationError(
        'account',
        'WalletClient must have an account configured to sign evidence.',
      );
    }
    signerAddress = getAddress(account.account.address);
    rawSignature = await account.signTypedData({
      account: account.account,
      domain: {
        name: typedData.domain.name,
        version: typedData.domain.version,
        chainId: typedData.domain.chainId,
        verifyingContract: typedData.domain.verifyingContract,
      },
      types: typedData.types,
      primaryType: typedData.primaryType,
      message: typedData.message,
    });
  } else {
    signerAddress = getAddress(account.address);
    rawSignature = await account.signTypedData({
      domain: {
        name: typedData.domain.name,
        version: typedData.domain.version,
        chainId: typedData.domain.chainId,
        verifyingContract: typedData.domain.verifyingContract,
      },
      types: typedData.types,
      primaryType: typedData.primaryType,
      message: typedData.message,
    });
  }

  const signature = normalizeSignatureV(rawSignature);
  const digest = hashEvidenceTypedData(typedData);
  const evidenceId = computeEvidenceIdFromDigest(digest, signerAddress);

  return {
    signature,
    digest,
    evidenceId,
    signer: signerAddress,
    typedData,
    evidence: typedData.message,
  };
}
