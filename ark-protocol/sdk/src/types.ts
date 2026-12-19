import type {
  Account,
  Address,
  Chain,
  Hash,
  Hex,
  PublicClient,
  TransactionReceipt,
  Transport,
  WalletClient,
} from 'viem';

export type Uint64Input = bigint | number;

export const ProposalStatus = {
  None: 0,
  Pending: 1,
  Challenged: 2,
  Finalized: 3,
  Rejected: 4,
  Expired: 5,
} as const;

export type ProposalStatus = (typeof ProposalStatus)[keyof typeof ProposalStatus];

export const PROPOSAL_STATUS_LABELS: Readonly<Record<ProposalStatus, string>> = {
  [ProposalStatus.None]: 'None',
  [ProposalStatus.Pending]: 'Pending',
  [ProposalStatus.Challenged]: 'Challenged',
  [ProposalStatus.Finalized]: 'Finalized',
  [ProposalStatus.Rejected]: 'Rejected',
  [ProposalStatus.Expired]: 'Expired',
};

export const ExpiryReason = {
  None: 0,
  Superseded: 1,
  FinalizationWindowElapsed: 2,
  ResolverTimeout: 3,
} as const;

export type ExpiryReason = (typeof ExpiryReason)[keyof typeof ExpiryReason];

export const EXPIRY_REASON_LABELS: Readonly<Record<ExpiryReason, string>> = {
  [ExpiryReason.None]: 'None',
  [ExpiryReason.Superseded]: 'Superseded',
  [ExpiryReason.FinalizationWindowElapsed]: 'FinalizationWindowElapsed',
  [ExpiryReason.ResolverTimeout]: 'ResolverTimeout',
};

export interface ArkAddresses {
  registry: Address;
  evidence: Address;
  stateEngine: Address;
  hub?: Address;
}

export interface FullArkAddresses extends ArkAddresses {
  hub: Address;
}

export interface SchemaRecord {
  readonly initialState: Hex;
  readonly stateCount: number;
  readonly exists: boolean;
}

export interface PolicyConfigInput {
  readonly schemaId: Hex;
  readonly previousPolicyId: Hex;
  readonly minParticipants: number;
  readonly minAgreeing: number;
  readonly minAgreementBps: number;
  readonly minParticipationBps: number;
  readonly evidenceTTL: number;
  readonly challengePeriod: number;
  readonly resolutionTimeout: number;
  readonly verifier: Address;
  readonly resolver: Address;
}

export interface PolicyRecord {
  readonly schemaId: Hex;
  readonly familyId: Hex;
  readonly previousPolicyId: Hex;
  readonly version: number;
  readonly minParticipants: number;
  readonly minAgreeing: number;
  readonly minAgreementBps: number;
  readonly minParticipationBps: number;
  readonly evidenceTTL: number;
  readonly challengePeriod: number;
  readonly resolutionTimeout: number;
  readonly verifier: Address;
  readonly resolver: Address;
  readonly exists: boolean;
}

export interface SubjectRecord {
  readonly creator: Address;
  readonly createdAt: bigint;
  readonly sourceCount: number;
  readonly active: boolean;
  readonly exists: boolean;
  readonly schemaId: Hex;
  readonly policyId: Hex;
  readonly metadataHash: Hex;
}

export interface SourceRecord {
  readonly signer: Address;
  readonly activeSince: bigint;
  readonly active: boolean;
  readonly exists: boolean;
}

export interface SourceInfo {
  readonly sourceId: Hex;
  readonly signer: Address;
  readonly activeSince: bigint;
  readonly active: boolean;
}

export interface EvidenceRecord {
  readonly subjectId: Hex;
  readonly sourceId: Hex;
  readonly evidenceHash: Hex;
  readonly outcome: Hex;
  readonly signer: Address;
  readonly observedAt: bigint;
  readonly exists: boolean;
  readonly validUntil: bigint;
  readonly nonce: bigint;
}

export interface LatestEvidenceResult {
  readonly evidenceId: Hex;
  readonly record: EvidenceRecord;
}

export interface SubjectSourceEvidence {
  readonly source: SourceInfo;
  readonly evidenceId: Hex;
  readonly record: EvidenceRecord;
}

export interface StateRecord {
  readonly currentState: Hex;
  readonly version: bigint;
  readonly lastTransitionAt: bigint;
  readonly initialized: boolean;
  readonly lastTransitionId: Hex;
}

export interface ProposalRecord {
  readonly subjectId: Hex;
  readonly policyId: Hex;
  readonly fromState: Hex;
  readonly toState: Hex;
  readonly evidenceRoot: Hex;
  readonly subjectVersion: bigint;
  readonly proposedAt: bigint;
  readonly challengeDeadline: bigint;
  readonly expiresAt: bigint;
  readonly proposer: Address;
  readonly challengedAt: bigint;
  readonly status: ProposalStatus;
  readonly participants: number;
  readonly agreeing: number;
}

export interface RegistryBounds {
  readonly maxStatesPerSchema: bigint;
  readonly maxSourcesPerSubject: bigint;
  readonly maxDuration: bigint;
}

export interface HubModules {
  readonly registry: Address;
  readonly evidence: Address;
  readonly stateEngine: Address;
  readonly protocolVersion: bigint;
}

export interface ArkEip712Domain {
  readonly name: string;
  readonly version: string;
  readonly chainId: bigint;
  readonly verifyingContract: Address;
}

export interface EvidenceInput {
  readonly subjectId: Hex;
  readonly sourceId: Hex;
  readonly evidenceHash: Hex;
  readonly outcome: Hex;
  readonly observedAt: Uint64Input;
  readonly validUntil: Uint64Input;
  readonly nonce: Uint64Input;
}

export interface EvidenceMessage {
  readonly subjectId: Hex;
  readonly sourceId: Hex;
  readonly evidenceHash: Hex;
  readonly outcome: Hex;
  readonly observedAt: bigint;
  readonly validUntil: bigint;
  readonly nonce: bigint;
}

export interface ArkWriteOptions {
  readonly account?: Account | Address;
  readonly chain?: Chain | null;
  readonly gas?: bigint;
  readonly nonce?: number;
}

export interface WaitForReceiptOptions {
  readonly confirmations?: number;
  readonly pollingInterval?: number;
  readonly timeout?: number;
}

export interface ArkTransactionReceipt<TEvent> {
  readonly receipt: TransactionReceipt;
  readonly events: readonly TEvent[];
}

export interface ArkWriteResult<TEvent> {
  readonly hash: Hash;
  readonly wait: (options?: WaitForReceiptOptions) => Promise<ArkTransactionReceipt<TEvent>>;
}

export type AnyPublicClient = PublicClient<Transport, Chain | undefined>;
export type AnyWalletClient = WalletClient<Transport, Chain | undefined, Account | undefined>;

export interface ArkClientOptions {
  readonly publicClient: AnyPublicClient;
  readonly walletClient?: AnyWalletClient;
  readonly addresses: ArkAddresses;
}
