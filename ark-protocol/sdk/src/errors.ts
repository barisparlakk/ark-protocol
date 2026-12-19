import { BaseError, decodeErrorResult, isHex, type Address, type Hex } from 'viem';

import {
  arkEvidenceAbi,
  arkHubAbi,
  arkRegistryAbi,
  arkStateEngineAbi,
} from './abi/index.js';
import {
  PROPOSAL_STATUS_LABELS,
  type ProposalStatus,
} from './types.js';

export const arkCombinedAbi = [
  ...arkRegistryAbi,
  ...arkEvidenceAbi,
  ...arkStateEngineAbi,
  ...arkHubAbi,
] as const;

export type EmptyErrorArgs = Readonly<Record<string, never>>;

export type ArkDecodedError =
  // ArkRegistry (and shared with ArkHub / ArkStateEngine)
  | { readonly name: 'InvalidMigration'; readonly args: { readonly fromPolicyId: Hex; readonly toPolicyId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidPolicy'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSchema'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSource'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'PolicyAlreadyExists'; readonly args: { readonly policyId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'PolicyHasSuccessor'; readonly args: { readonly policyId: Hex; readonly successorId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'PolicyNotFound'; readonly args: { readonly policyId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SchemaAlreadyExists'; readonly args: { readonly schemaId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SchemaNotFound'; readonly args: { readonly schemaId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SignerAlreadyBound'; readonly args: { readonly signer: Address; readonly sourceId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SubjectAlreadyExists'; readonly args: { readonly subjectId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SubjectNotFound'; readonly args: { readonly subjectId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'TooManySources'; readonly args: { readonly max: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'Unauthorized'; readonly args: { readonly caller: Address }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ZeroAddress'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  // ArkEvidence (and shared with ArkStateEngine)
  | { readonly name: 'EvidenceTTLExceeded'; readonly args: { readonly span: bigint; readonly maxTTL: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidEvidenceHash'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidObservationWindow'; readonly args: { readonly observedAt: bigint; readonly validUntil: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidOutcome'; readonly args: { readonly outcome: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidRegistry'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSignatureLength'; readonly args: { readonly length: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSignatureS'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSignatureV'; readonly args: { readonly v: number }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidSigner'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'NonceOutOfRange'; readonly args: { readonly nonce: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'StaleObservation'; readonly args: { readonly observedAt: bigint; readonly latestObservedAt: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'SubjectNotActive'; readonly args: { readonly subjectId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'UnauthorizedSource'; readonly args: { readonly sourceId: Hex; readonly signer: Address }; readonly message: string; readonly data?: Hex }
  // ArkStateEngine
  | { readonly name: 'AlreadyChallenged'; readonly args: { readonly proposalId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ChallengeWindowActive'; readonly args: { readonly challengeDeadline: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ChallengeWindowClosed'; readonly args: { readonly challengeDeadline: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'FinalizationWindowElapsed'; readonly args: { readonly expiresAt: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InsufficientAgreement'; readonly args: { readonly agreeing: bigint; readonly participants: bigint; readonly requiredBps: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InsufficientGasForVerifier'; readonly args: { readonly available: bigint; readonly required: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InsufficientParticipation'; readonly args: { readonly participants: bigint; readonly required: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InsufficientParticipationShare'; readonly args: { readonly participants: bigint; readonly activeSources: bigint; readonly minParticipationBps: number }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InsufficientQuorum'; readonly args: { readonly agreeing: bigint; readonly required: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidModule'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidProposalStatus'; readonly args: { readonly proposalId: Hex; readonly status: ProposalStatus }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidReasonHash'; readonly args: EmptyErrorArgs; readonly message: string; readonly data?: Hex }
  | { readonly name: 'InvalidTargetState'; readonly args: { readonly toState: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ProposalAlreadyExists'; readonly args: { readonly proposalId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ProposalNotExpirable'; readonly args: { readonly proposalId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'ResolutionWindowClosed'; readonly args: { readonly resolveBy: bigint }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'StaleProposal'; readonly args: { readonly proposalId: Hex }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'UnauthorizedChallenger'; readonly args: { readonly caller: Address }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'UnauthorizedResolver'; readonly args: { readonly caller: Address }; readonly message: string; readonly data?: Hex }
  | { readonly name: 'VerifierRejected'; readonly args: { readonly verifier: Address }; readonly message: string; readonly data?: Hex };

export type ArkErrorName = ArkDecodedError['name'];

export class ArkContractError extends Error {
  readonly decoded: ArkDecodedError;
  readonly errorName: ArkErrorName;
  readonly args: ArkDecodedError['args'];

  constructor(decoded: ArkDecodedError, options?: { cause?: unknown }) {
    super(decoded.message, options);
    this.name = 'ArkContractError';
    this.decoded = decoded;
    this.errorName = decoded.name;
    this.args = decoded.args;
  }
}

export function isArkErrorName<TName extends ArkErrorName>(
  error: ArkDecodedError | null | undefined,
  name: TName,
): error is Extract<ArkDecodedError, { readonly name: TName }> {
  return error?.name === name;
}

function buildDecodedError(
  errorName: string,
  rawArgs: readonly unknown[] | undefined,
  data?: Hex,
): ArkDecodedError | null {
  const args = rawArgs ?? [];
  const withData = <T extends Omit<ArkDecodedError, 'data'>>(entry: T): T & { readonly data?: Hex } =>
    data !== undefined ? { ...entry, data } : entry;

  switch (errorName) {
    case 'InvalidMigration': {
      const fromPolicyId = args[0] as Hex;
      const toPolicyId = args[1] as Hex;
      return withData({
        name: 'InvalidMigration',
        args: { fromPolicyId, toPolicyId },
        message: `Cannot migrate subject policy from ${fromPolicyId} to ${toPolicyId}: target policy must be a higher version in the same family.`,
      });
    }
    case 'InvalidPolicy':
      return withData({
        name: 'InvalidPolicy',
        args: {},
        message: 'Policy configuration is invalid: check threshold bounds, durations, and verifier address.',
      });
    case 'InvalidSchema':
      return withData({
        name: 'InvalidSchema',
        args: {},
        message: 'Schema definition is invalid: check state count, uniqueness, non-zero state ids, and initial state.',
      });
    case 'InvalidSource':
      return withData({
        name: 'InvalidSource',
        args: {},
        message: 'Source configuration is invalid: source id and signer address must be non-zero.',
      });
    case 'PolicyAlreadyExists': {
      const policyId = args[0] as Hex;
      return withData({
        name: 'PolicyAlreadyExists',
        args: { policyId },
        message: `Policy ${policyId} is already registered.`,
      });
    }
    case 'PolicyHasSuccessor': {
      const policyId = args[0] as Hex;
      const successorId = args[1] as Hex;
      return withData({
        name: 'PolicyHasSuccessor',
        args: { policyId, successorId },
        message: `Policy ${policyId} already has successor policy ${successorId}.`,
      });
    }
    case 'PolicyNotFound': {
      const policyId = args[0] as Hex;
      return withData({
        name: 'PolicyNotFound',
        args: { policyId },
        message: `Policy ${policyId} was not found.`,
      });
    }
    case 'SchemaAlreadyExists': {
      const schemaId = args[0] as Hex;
      return withData({
        name: 'SchemaAlreadyExists',
        args: { schemaId },
        message: `Schema ${schemaId} is already registered.`,
      });
    }
    case 'SchemaNotFound': {
      const schemaId = args[0] as Hex;
      return withData({
        name: 'SchemaNotFound',
        args: { schemaId },
        message: `Schema ${schemaId} was not found.`,
      });
    }
    case 'SignerAlreadyBound': {
      const signer = args[0] as Address;
      const sourceId = args[1] as Hex;
      return withData({
        name: 'SignerAlreadyBound',
        args: { signer, sourceId },
        message: `Signer ${signer} is already bound to active source ${sourceId} on this subject.`,
      });
    }
    case 'SubjectAlreadyExists': {
      const subjectId = args[0] as Hex;
      return withData({
        name: 'SubjectAlreadyExists',
        args: { subjectId },
        message: `Subject ${subjectId} already exists.`,
      });
    }
    case 'SubjectNotFound': {
      const subjectId = args[0] as Hex;
      return withData({
        name: 'SubjectNotFound',
        args: { subjectId },
        message: `Subject ${subjectId} was not found.`,
      });
    }
    case 'TooManySources': {
      const max = BigInt(args[0] as bigint | number);
      return withData({
        name: 'TooManySources',
        args: { max },
        message: `Subject has reached the maximum of ${max.toString()} configured sources.`,
      });
    }
    case 'Unauthorized': {
      const caller = args[0] as Address;
      return withData({
        name: 'Unauthorized',
        args: { caller },
        message: `Caller ${caller} is not authorized to perform this action.`,
      });
    }
    case 'ZeroAddress':
      return withData({
        name: 'ZeroAddress',
        args: {},
        message: 'Address cannot be the zero address.',
      });
    case 'EvidenceTTLExceeded': {
      const span = BigInt(args[0] as bigint | number);
      const maxTTL = BigInt(args[1] as bigint | number);
      return withData({
        name: 'EvidenceTTLExceeded',
        args: { span, maxTTL },
        message: `Evidence validity window (${span.toString()}s) exceeds the policy TTL (${maxTTL.toString()}s).`,
      });
    }
    case 'InvalidEvidenceHash':
      return withData({
        name: 'InvalidEvidenceHash',
        args: {},
        message: 'Evidence payload hash cannot be zero.',
      });
    case 'InvalidObservationWindow': {
      const observedAt = BigInt(args[0] as bigint | number);
      const validUntil = BigInt(args[1] as bigint | number);
      return withData({
        name: 'InvalidObservationWindow',
        args: { observedAt, validUntil },
        message: `Observation window [${observedAt.toString()}, ${validUntil.toString()}] is invalid for the subject creation time or current block timestamp.`,
      });
    }
    case 'InvalidOutcome': {
      const outcome = args[0] as Hex;
      return withData({
        name: 'InvalidOutcome',
        args: { outcome },
        message: `Outcome ${outcome} is not a valid state in the subject's schema.`,
      });
    }
    case 'InvalidRegistry':
      return withData({
        name: 'InvalidRegistry',
        args: {},
        message: 'Registry contract address is invalid.',
      });
    case 'InvalidSignatureLength': {
      const length = BigInt(args[0] as bigint | number);
      return withData({
        name: 'InvalidSignatureLength',
        args: { length },
        message: `Signature length is ${length.toString()} bytes; expected 65 bytes.`,
      });
    }
    case 'InvalidSignatureS':
      return withData({
        name: 'InvalidSignatureS',
        args: {},
        message: 'Signature s value is not canonical low-s.',
      });
    case 'InvalidSignatureV': {
      const v = Number(args[0] as number | bigint);
      return withData({
        name: 'InvalidSignatureV',
        args: { v },
        message: `Signature recovery id v=${v} is invalid; expected 27 or 28.`,
      });
    }
    case 'InvalidSigner':
      return withData({
        name: 'InvalidSigner',
        args: {},
        message: 'Signature recovery returned the zero address.',
      });
    case 'NonceOutOfRange': {
      const nonce = BigInt(args[0] as bigint | number);
      return withData({
        name: 'NonceOutOfRange',
        args: { nonce },
        message: `Evidence nonce ${nonce.toString()} exceeds uint64 maximum.`,
      });
    }
    case 'StaleObservation': {
      const observedAt = BigInt(args[0] as bigint | number);
      const latestObservedAt = BigInt(args[1] as bigint | number);
      return withData({
        name: 'StaleObservation',
        args: { observedAt, latestObservedAt },
        message: `Observation timestamp ${observedAt.toString()} is not strictly newer than latest recorded observation ${latestObservedAt.toString()}.`,
      });
    }
    case 'SubjectNotActive': {
      const subjectId = args[0] as Hex;
      return withData({
        name: 'SubjectNotActive',
        args: { subjectId },
        message: `Subject ${subjectId} does not exist or is inactive.`,
      });
    }
    case 'UnauthorizedSource': {
      const sourceId = args[0] as Hex;
      const signer = args[1] as Address;
      return withData({
        name: 'UnauthorizedSource',
        args: { sourceId, signer },
        message: `Signer ${signer} is not authorized for active source ${sourceId}.`,
      });
    }
    case 'AlreadyChallenged': {
      const proposalId = args[0] as Hex;
      return withData({
        name: 'AlreadyChallenged',
        args: { proposalId },
        message: `Caller has already challenged proposal ${proposalId}.`,
      });
    }
    case 'ChallengeWindowActive': {
      const challengeDeadline = BigInt(args[0] as bigint | number);
      return withData({
        name: 'ChallengeWindowActive',
        args: { challengeDeadline },
        message: `Proposal cannot be finalized while the challenge window is still open until ${challengeDeadline.toString()}.`,
      });
    }
    case 'ChallengeWindowClosed': {
      const challengeDeadline = BigInt(args[0] as bigint | number);
      return withData({
        name: 'ChallengeWindowClosed',
        args: { challengeDeadline },
        message: `Challenge window closed at ${challengeDeadline.toString()}.`,
      });
    }
    case 'FinalizationWindowElapsed': {
      const expiresAt = BigInt(args[0] as bigint | number);
      return withData({
        name: 'FinalizationWindowElapsed',
        args: { expiresAt },
        message: `Proposal finalization window elapsed at ${expiresAt.toString()}.`,
      });
    }
    case 'InsufficientAgreement': {
      const agreeing = BigInt(args[0] as bigint | number);
      const participants = BigInt(args[1] as bigint | number);
      const requiredBps = BigInt(args[2] as bigint | number);
      return withData({
        name: 'InsufficientAgreement',
        args: { agreeing, participants, requiredBps },
        message: `Insufficient agreement: ${agreeing.toString()} of ${participants.toString()} participants agree, below required ${requiredBps.toString()} bps.`,
      });
    }
    case 'InsufficientGasForVerifier': {
      const available = BigInt(args[0] as bigint | number);
      const required = BigInt(args[1] as bigint | number);
      return withData({
        name: 'InsufficientGasForVerifier',
        args: { available, required },
        message: `Insufficient gas for external verifier: ${available.toString()} available, ${required.toString()} required.`,
      });
    }
    case 'InsufficientParticipation': {
      const participants = BigInt(args[0] as bigint | number);
      const required = BigInt(args[1] as bigint | number);
      return withData({
        name: 'InsufficientParticipation',
        args: { participants, required },
        message: `Insufficient participation: ${participants.toString()} counted sources, ${required.toString()} required.`,
      });
    }
    case 'InsufficientParticipationShare': {
      const participants = BigInt(args[0] as bigint | number);
      const activeSources = BigInt(args[1] as bigint | number);
      const minParticipationBps = Number(args[2] as number | bigint);
      return withData({
        name: 'InsufficientParticipationShare',
        args: { participants, activeSources, minParticipationBps },
        message: `Insufficient participation share: ${participants.toString()} of ${activeSources.toString()} active sources participated, below required ${minParticipationBps} bps.`,
      });
    }
    case 'InsufficientQuorum': {
      const agreeing = BigInt(args[0] as bigint | number);
      const required = BigInt(args[1] as bigint | number);
      return withData({
        name: 'InsufficientQuorum',
        args: { agreeing, required },
        message: `Insufficient quorum: ${agreeing.toString()} agreeing sources, ${required.toString()} required.`,
      });
    }
    case 'InvalidModule':
      return withData({
        name: 'InvalidModule',
        args: {},
        message: 'Protocol module wiring is invalid.',
      });
    case 'InvalidProposalStatus': {
      const proposalId = args[0] as Hex;
      const status = Number(args[1] as number | bigint) as ProposalStatus;
      const label = PROPOSAL_STATUS_LABELS[status] ?? `Unknown(${status})`;
      return withData({
        name: 'InvalidProposalStatus',
        args: { proposalId, status },
        message: `Proposal ${proposalId} is in invalid status ${label} (${status}) for this action.`,
      });
    }
    case 'InvalidReasonHash':
      return withData({
        name: 'InvalidReasonHash',
        args: {},
        message: 'Challenge reason hash cannot be zero.',
      });
    case 'InvalidTargetState': {
      const toState = args[0] as Hex;
      return withData({
        name: 'InvalidTargetState',
        args: { toState },
        message: `Target state ${toState} is not a valid state transition from the subject's current state.`,
      });
    }
    case 'ProposalAlreadyExists': {
      const proposalId = args[0] as Hex;
      return withData({
        name: 'ProposalAlreadyExists',
        args: { proposalId },
        message: `Proposal ${proposalId} already exists for this evidence snapshot.`,
      });
    }
    case 'ProposalNotExpirable': {
      const proposalId = args[0] as Hex;
      return withData({
        name: 'ProposalNotExpirable',
        args: { proposalId },
        message: `Proposal ${proposalId} is not currently expirable.`,
      });
    }
    case 'ResolutionWindowClosed': {
      const resolveBy = BigInt(args[0] as bigint | number);
      return withData({
        name: 'ResolutionWindowClosed',
        args: { resolveBy },
        message: `Challenge resolution window closed at ${resolveBy.toString()}.`,
      });
    }
    case 'StaleProposal': {
      const proposalId = args[0] as Hex;
      return withData({
        name: 'StaleProposal',
        args: { proposalId },
        message: `Proposal ${proposalId} is stale because the subject state, version, or policy has moved.`,
      });
    }
    case 'UnauthorizedChallenger': {
      const caller = args[0] as Address;
      return withData({
        name: 'UnauthorizedChallenger',
        args: { caller },
        message: `Caller ${caller} is not allowed to challenge this proposal (must be creator or active source signer, and never the resolver).`,
      });
    }
    case 'UnauthorizedResolver': {
      const caller = args[0] as Address;
      return withData({
        name: 'UnauthorizedResolver',
        args: { caller },
        message: `Caller ${caller} is not the policy resolver for this proposal.`,
      });
    }
    case 'VerifierRejected': {
      const verifier = args[0] as Address;
      return withData({
        name: 'VerifierRejected',
        args: { verifier },
        message: `External verifier ${verifier} rejected the transition.`,
      });
    }
    default:
      return null;
  }
}

function tryDecodeHexData(data: Hex): ArkDecodedError | null {
  if (data.length < 10) return null;
  try {
    const decoded = decodeErrorResult({
      abi: arkCombinedAbi,
      data,
    });
    return buildDecodedError(decoded.errorName, decoded.args, data);
  } catch {
    return null;
  }
}

function extractRevertHex(value: unknown, seen = new Set<unknown>()): Hex | null {
  if (typeof value === 'string') {
    return isHex(value) && value.length >= 10 ? value : null;
  }
  if (!value || typeof value !== 'object' || seen.has(value)) {
    return null;
  }
  seen.add(value);

  const record = value as Record<string, unknown>;

  if (typeof record.raw === 'string' && isHex(record.raw) && record.raw.length >= 10) {
    return record.raw;
  }
  if (typeof record.data === 'string' && isHex(record.data) && record.data.length >= 10) {
    return record.data;
  }
  if (record.data && typeof record.data === 'object') {
    const nested = extractRevertHex(record.data, seen);
    if (nested) return nested;
  }
  if (record.cause) {
    const fromCause = extractRevertHex(record.cause, seen);
    if (fromCause) return fromCause;
  }
  return null;
}

function extractDecodedFromObject(
  value: unknown,
  seen = new Set<unknown>(),
): ArkDecodedError | null {
  if (!value || typeof value !== 'object' || seen.has(value)) {
    return null;
  }
  seen.add(value);

  if (value instanceof ArkContractError) {
    return value.decoded;
  }

  const record = value as Record<string, unknown>;

  if (record.data && typeof record.data === 'object') {
    const dataObj = record.data as Record<string, unknown>;
    if (typeof dataObj.errorName === 'string') {
      const rawHex =
        typeof record.raw === 'string' && isHex(record.raw) ? record.raw : undefined;
      const built = buildDecodedError(
        dataObj.errorName,
        Array.isArray(dataObj.args) ? dataObj.args : undefined,
        rawHex,
      );
      if (built) return built;
    }
  }

  if (typeof record.raw === 'string' && isHex(record.raw)) {
    const decoded = tryDecodeHexData(record.raw);
    if (decoded) return decoded;
  }

  if (typeof record.data === 'string' && isHex(record.data)) {
    const decoded = tryDecodeHexData(record.data);
    if (decoded) return decoded;
  }

  if (record.cause) {
    const fromCause = extractDecodedFromObject(record.cause, seen);
    if (fromCause) return fromCause;
  }

  return null;
}

/**
 * Decodes an ARK Protocol custom error from raw revert hex, a viem error, or an ArkContractError.
 * Returns `null` if the error is not a recognized ARK Protocol custom error.
 */
export function decodeArkError(error: unknown): ArkDecodedError | null {
  if (error instanceof ArkContractError) {
    return error.decoded;
  }

  if (typeof error === 'string' && isHex(error)) {
    return tryDecodeHexData(error);
  }

  if (error instanceof BaseError) {
    let found: ArkDecodedError | null = null;
    error.walk((node) => {
      if (found) return false;
      const decoded = extractDecodedFromObject(node);
      if (decoded) {
        found = decoded;
        return true;
      }
      return false;
    });
    if (found) return found;
  }

  const direct = extractDecodedFromObject(error);
  if (direct) return direct;

  const hex = extractRevertHex(error);
  if (hex) {
    return tryDecodeHexData(hex);
  }

  return null;
}

export function formatArkError(error: ArkDecodedError): string {
  return `${error.name}: ${error.message}`;
}

export function wrapArkContractError(error: unknown): never {
  if (error instanceof ArkContractError) {
    throw error;
  }
  const decoded = decodeArkError(error);
  if (decoded) {
    throw new ArkContractError(decoded, { cause: error });
  }
  throw error;
}
