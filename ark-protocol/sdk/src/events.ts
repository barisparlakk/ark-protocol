import {
  decodeEventLog,
  getAbiItem,
  getAddress,
  type Address,
  type BlockNumber,
  type BlockTag,
  type Hash,
  type Hex,
  type Log,
} from 'viem';

import {
  arkEvidenceAbi,
  arkHubAbi,
  arkRegistryAbi,
  arkStateEngineAbi,
  type ArkContractName,
} from './abi/index.js';
import {
  ExpiryReason,
  ProposalStatus,
  type AnyPublicClient,
  type ArkAddresses,
  type PolicyRecord,
} from './types.js';

export interface ArkLogMeta {
  readonly contract: ArkContractName;
  readonly address: Address;
  readonly blockNumber: bigint;
  readonly blockHash: Hash | null;
  readonly transactionHash: Hash;
  readonly transactionIndex: number;
  readonly logIndex: number;
  readonly removed: boolean;
}

export type ArkEvent =
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry' | 'ArkHub';
      readonly eventName: 'OwnershipTransferStarted';
      readonly args: { readonly previousOwner: Address; readonly newOwner: Address };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry' | 'ArkHub';
      readonly eventName: 'OwnershipTransferred';
      readonly args: { readonly previousOwner: Address; readonly newOwner: Address };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkHub';
      readonly eventName: 'ModuleUpdated';
      readonly args: { readonly module: Hex; readonly previous: Address; readonly current: Address };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'SchemaRegistered';
      readonly args: { readonly schemaId: Hex; readonly initialState: Hex; readonly stateIds: readonly Hex[] };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'PolicyRegistered';
      readonly args: {
        readonly policyId: Hex;
        readonly familyId: Hex;
        readonly schemaId: Hex;
        readonly previousPolicyId: Hex;
        readonly version: number;
        readonly policy: PolicyRecord;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'SubjectCreated';
      readonly args: {
        readonly subjectId: Hex;
        readonly creator: Address;
        readonly policyId: Hex;
        readonly schemaId: Hex;
        readonly salt: Hex;
        readonly metadataHash: Hex;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'SubjectActiveSet';
      readonly args: { readonly subjectId: Hex; readonly active: boolean };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'SubjectPolicyMigrated';
      readonly args: { readonly subjectId: Hex; readonly fromPolicyId: Hex; readonly toPolicyId: Hex };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkRegistry';
      readonly eventName: 'SourceConfigured';
      readonly args: {
        readonly subjectId: Hex;
        readonly sourceId: Hex;
        readonly signer: Address;
        readonly previousSigner: Address;
        readonly active: boolean;
        readonly activeSince: bigint;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkEvidence';
      readonly eventName: 'EvidenceSubmitted';
      readonly args: {
        readonly evidenceId: Hex;
        readonly subjectId: Hex;
        readonly sourceId: Hex;
        readonly signer: Address;
        readonly outcome: Hex;
        readonly evidenceHash: Hex;
        readonly observedAt: bigint;
        readonly validUntil: bigint;
        readonly nonce: bigint;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'StateInitialized';
      readonly args: { readonly subjectId: Hex; readonly initialState: Hex };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'TransitionProposed';
      readonly args: {
        readonly proposalId: Hex;
        readonly subjectId: Hex;
        readonly proposer: Address;
        readonly policyId: Hex;
        readonly subjectVersion: bigint;
        readonly fromState: Hex;
        readonly toState: Hex;
        readonly evidenceRoot: Hex;
        readonly evidenceIds: readonly Hex[];
        readonly agreeing: number;
        readonly participants: number;
        readonly challengeDeadline: bigint;
        readonly expiresAt: bigint;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'TransitionChallenged';
      readonly args: {
        readonly proposalId: Hex;
        readonly subjectId: Hex;
        readonly challenger: Address;
        readonly reasonHash: Hex;
        readonly resolveBy: bigint;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'ChallengeResolved';
      readonly args: {
        readonly proposalId: Hex;
        readonly subjectId: Hex;
        readonly resolver: Address;
        readonly challengeUpheld: boolean;
        readonly challengeDeadline: bigint;
        readonly expiresAt: bigint;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'ProposalExpired';
      readonly args: {
        readonly proposalId: Hex;
        readonly subjectId: Hex;
        readonly reason: ExpiryReason;
      };
    })
  | (ArkLogMeta & {
      readonly contract: 'ArkStateEngine';
      readonly eventName: 'StateTransitioned';
      readonly args: {
        readonly subjectId: Hex;
        readonly proposalId: Hex;
        readonly finalizer: Address;
        readonly previousState: Hex;
        readonly newState: Hex;
        readonly version: bigint;
        readonly evidenceRoot: Hex;
        readonly evidenceIds: readonly Hex[];
        readonly agreeing: number;
        readonly participants: number;
      };
    });

export type ArkEventName = ArkEvent['eventName'];

export type ArkTimelineEntry =
  | (Extract<ArkEvent, { readonly eventName: 'SubjectCreated' }> & {
      readonly kind: 'subject_created';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'SubjectActiveSet' }> & {
      readonly kind: 'subject_active_set';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'SubjectPolicyMigrated' }> & {
      readonly kind: 'subject_policy_migrated';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'SourceConfigured' }> & {
      readonly kind: 'source_configured';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'EvidenceSubmitted' }> & {
      readonly kind: 'evidence_submitted';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'StateInitialized' }> & {
      readonly kind: 'state_initialized';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'TransitionProposed' }> & {
      readonly kind: 'transition_proposed';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'TransitionChallenged' }> & {
      readonly kind: 'transition_challenged';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'ChallengeResolved' }> & {
      readonly kind: 'challenge_resolved';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'ProposalExpired' }> & {
      readonly kind: 'proposal_expired';
      readonly subjectId: Hex;
    })
  | (Extract<ArkEvent, { readonly eventName: 'StateTransitioned' }> & {
      readonly kind: 'state_transitioned';
      readonly subjectId: Hex;
    });

export type ArkTimelineKind = ArkTimelineEntry['kind'];

export interface DecodeArkLogOptions {
  readonly contract?: ArkContractName;
  readonly addresses?: ArkAddresses;
}

export type RawLogInput = Pick<
  Log<bigint, number, boolean>,
  'address' | 'data' | 'topics' | 'blockNumber' | 'blockHash' | 'transactionHash' | 'transactionIndex' | 'logIndex' | 'removed'
>;

function extractLogMeta(log: RawLogInput, contract: ArkContractName): ArkLogMeta {
  return {
    contract,
    address: getAddress(log.address),
    blockNumber: log.blockNumber ?? 0n,
    blockHash: log.blockHash ?? null,
    transactionHash: (log.transactionHash ?? '0x0000000000000000000000000000000000000000000000000000000000000000') as Hash,
    transactionIndex: log.transactionIndex ?? 0,
    logIndex: log.logIndex ?? 0,
    removed: log.removed ?? false,
  };
}

function matchContractByAddress(address: Address, addresses: ArkAddresses): ArkContractName | null {
  const lower = address.toLowerCase();
  if (addresses.registry.toLowerCase() === lower) return 'ArkRegistry';
  if (addresses.evidence.toLowerCase() === lower) return 'ArkEvidence';
  if (addresses.stateEngine.toLowerCase() === lower) return 'ArkStateEngine';
  if (addresses.hub && addresses.hub.toLowerCase() === lower) return 'ArkHub';
  return null;
}

function decodeForContract(log: RawLogInput, contract: ArkContractName): ArkEvent | null {
  const topics = log.topics as [] | [Hex, ...Hex[]];
  if (topics.length === 0) return null;

  try {
    switch (contract) {
      case 'ArkRegistry': {
        const decoded = decodeEventLog({
          abi: arkRegistryAbi,
          data: log.data,
          topics,
          strict: true,
        });
        return {
          ...extractLogMeta(log, 'ArkRegistry'),
          contract: 'ArkRegistry',
          eventName: decoded.eventName,
          args: decoded.args,
        } as ArkEvent;
      }
      case 'ArkEvidence': {
        const decoded = decodeEventLog({
          abi: arkEvidenceAbi,
          data: log.data,
          topics,
          strict: true,
        });
        return {
          ...extractLogMeta(log, 'ArkEvidence'),
          contract: 'ArkEvidence',
          eventName: decoded.eventName,
          args: decoded.args,
        } as ArkEvent;
      }
      case 'ArkStateEngine': {
        const decoded = decodeEventLog({
          abi: arkStateEngineAbi,
          data: log.data,
          topics,
          strict: true,
        });
        return {
          ...extractLogMeta(log, 'ArkStateEngine'),
          contract: 'ArkStateEngine',
          eventName: decoded.eventName,
          args: decoded.args,
        } as ArkEvent;
      }
      case 'ArkHub': {
        const decoded = decodeEventLog({
          abi: arkHubAbi,
          data: log.data,
          topics,
          strict: true,
        });
        return {
          ...extractLogMeta(log, 'ArkHub'),
          contract: 'ArkHub',
          eventName: decoded.eventName,
          args: decoded.args,
        } as ArkEvent;
      }
    }
  } catch {
    return null;
  }
}

/**
 * Decodes a single raw EVM log into a typed ARK Protocol event, or returns `null` if unrecognized.
 */
export function decodeArkLog(log: RawLogInput, options?: DecodeArkLogOptions): ArkEvent | null {
  if (options?.contract) {
    return decodeForContract(log, options.contract);
  }
  if (options?.addresses) {
    const matched = matchContractByAddress(log.address, options.addresses);
    if (!matched) return null;
    return decodeForContract(log, matched);
  }

  const order: readonly ArkContractName[] = [
    'ArkStateEngine',
    'ArkEvidence',
    'ArkRegistry',
    'ArkHub',
  ];
  for (const contract of order) {
    const decoded = decodeForContract(log, contract);
    if (decoded) return decoded;
  }
  return null;
}

/**
 * Decodes an array of raw EVM logs into typed ARK Protocol events.
 */
export function decodeArkLogs(
  logs: readonly RawLogInput[],
  options?: DecodeArkLogOptions,
): ArkEvent[] {
  const result: ArkEvent[] = [];
  for (const log of logs) {
    const decoded = decodeArkLog(log, options);
    if (decoded) result.push(decoded);
  }
  return result;
}

/**
 * Converts a subject-scoped ArkEvent into an ArkTimelineEntry, or returns `null` for non-subject events.
 */
export function eventToTimelineEntry(event: ArkEvent): ArkTimelineEntry | null {
  switch (event.eventName) {
    case 'SubjectCreated':
      return { ...event, kind: 'subject_created', subjectId: event.args.subjectId };
    case 'SubjectActiveSet':
      return { ...event, kind: 'subject_active_set', subjectId: event.args.subjectId };
    case 'SubjectPolicyMigrated':
      return { ...event, kind: 'subject_policy_migrated', subjectId: event.args.subjectId };
    case 'SourceConfigured':
      return { ...event, kind: 'source_configured', subjectId: event.args.subjectId };
    case 'EvidenceSubmitted':
      return { ...event, kind: 'evidence_submitted', subjectId: event.args.subjectId };
    case 'StateInitialized':
      return { ...event, kind: 'state_initialized', subjectId: event.args.subjectId };
    case 'TransitionProposed':
      return { ...event, kind: 'transition_proposed', subjectId: event.args.subjectId };
    case 'TransitionChallenged':
      return { ...event, kind: 'transition_challenged', subjectId: event.args.subjectId };
    case 'ChallengeResolved':
      return { ...event, kind: 'challenge_resolved', subjectId: event.args.subjectId };
    case 'ProposalExpired':
      return { ...event, kind: 'proposal_expired', subjectId: event.args.subjectId };
    case 'StateTransitioned':
      return { ...event, kind: 'state_transitioned', subjectId: event.args.subjectId };
    default:
      return null;
  }
}

export function compareTimelineEntries(
  a: Pick<ArkLogMeta, 'blockNumber' | 'logIndex' | 'transactionIndex'>,
  b: Pick<ArkLogMeta, 'blockNumber' | 'logIndex' | 'transactionIndex'>,
): number {
  if (a.blockNumber !== b.blockNumber) {
    return a.blockNumber < b.blockNumber ? -1 : 1;
  }
  if (a.logIndex !== b.logIndex) {
    return a.logIndex - b.logIndex;
  }
  return a.transactionIndex - b.transactionIndex;
}

const evidenceSubmittedEvent = getAbiItem({ abi: arkEvidenceAbi, name: 'EvidenceSubmitted' });
const stateInitializedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'StateInitialized' });
const transitionProposedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'TransitionProposed' });
const transitionChallengedEvent = getAbiItem({
  abi: arkStateEngineAbi,
  name: 'TransitionChallenged',
});
const challengeResolvedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'ChallengeResolved' });
const proposalExpiredEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'ProposalExpired' });
const stateTransitionedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'StateTransitioned' });

const subjectCreatedEvent = getAbiItem({ abi: arkRegistryAbi, name: 'SubjectCreated' });
const subjectActiveSetEvent = getAbiItem({ abi: arkRegistryAbi, name: 'SubjectActiveSet' });
const subjectPolicyMigratedEvent = getAbiItem({
  abi: arkRegistryAbi,
  name: 'SubjectPolicyMigrated',
});
const sourceConfiguredEvent = getAbiItem({ abi: arkRegistryAbi, name: 'SourceConfigured' });

export interface GetTimelineParams {
  readonly subjectId: Hex;
  readonly fromBlock?: BlockNumber | BlockTag;
  readonly toBlock?: BlockNumber | BlockTag;
  /**
   * Include ArkRegistry subject lifecycle events (SubjectCreated, SubjectActiveSet,
   * SubjectPolicyMigrated, SourceConfigured). Defaults to `true`.
   */
  readonly includeRegistryEvents?: boolean;
}

export interface StandaloneGetTimelineParams extends GetTimelineParams {
  readonly publicClient: AnyPublicClient;
  readonly addresses: ArkAddresses;
}

/**
 * Rebuilds a subject's chronological history strictly from on-chain event logs,
 * ordered by `(blockNumber, logIndex)`.
 */
export async function getTimeline(
  params: StandaloneGetTimelineParams,
): Promise<ArkTimelineEntry[]> {
  const {
    publicClient,
    addresses,
    subjectId,
    fromBlock = 0n,
    toBlock = 'latest',
    includeRegistryEvents = true,
  } = params;

  const registryAddress = getAddress(addresses.registry);
  const evidenceAddress = getAddress(addresses.evidence);
  const engineAddress = getAddress(addresses.stateEngine);

  const queries: Array<Promise<{ contract: ArkContractName; logs: readonly RawLogInput[] }>> = [
    publicClient
      .getLogs({
        address: evidenceAddress,
        event: evidenceSubmittedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkEvidence' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: stateInitializedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: transitionProposedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: transitionChallengedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: challengeResolvedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: proposalExpiredEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
    publicClient
      .getLogs({
        address: engineAddress,
        event: stateTransitionedEvent,
        args: { subjectId },
        fromBlock,
        toBlock,
      })
      .then((logs) => ({ contract: 'ArkStateEngine' as const, logs })),
  ];

  if (includeRegistryEvents) {
    queries.push(
      publicClient
        .getLogs({
          address: registryAddress,
          event: subjectCreatedEvent,
          args: { subjectId },
          fromBlock,
          toBlock,
        })
        .then((logs) => ({ contract: 'ArkRegistry' as const, logs })),
      publicClient
        .getLogs({
          address: registryAddress,
          event: subjectActiveSetEvent,
          args: { subjectId },
          fromBlock,
          toBlock,
        })
        .then((logs) => ({ contract: 'ArkRegistry' as const, logs })),
      publicClient
        .getLogs({
          address: registryAddress,
          event: subjectPolicyMigratedEvent,
          args: { subjectId },
          fromBlock,
          toBlock,
        })
        .then((logs) => ({ contract: 'ArkRegistry' as const, logs })),
      publicClient
        .getLogs({
          address: registryAddress,
          event: sourceConfiguredEvent,
          args: { subjectId },
          fromBlock,
          toBlock,
        })
        .then((logs) => ({ contract: 'ArkRegistry' as const, logs })),
    );
  }

  const results = await Promise.all(queries);
  const entries: ArkTimelineEntry[] = [];

  for (const { contract, logs } of results) {
    for (const log of logs) {
      const event = decodeArkLog(log, { contract });
      if (!event) continue;
      const entry = eventToTimelineEntry(event);
      if (entry) entries.push(entry);
    }
  }

  entries.sort(compareTimelineEntries);
  return entries;
}

export interface WatchSubjectParams {
  readonly subjectId: Hex;
  readonly onEvent: (entry: ArkTimelineEntry) => void;
  readonly onError?: (error: Error) => void;
  /**
   * Watch ArkRegistry subject lifecycle events in addition to Evidence and StateEngine events.
   * Defaults to `true`.
   */
  readonly includeRegistryEvents?: boolean;
  readonly pollingInterval?: number;
  readonly poll?: true;
}

export interface StandaloneWatchSubjectParams extends WatchSubjectParams {
  readonly publicClient: AnyPublicClient;
  readonly addresses: ArkAddresses;
}

/**
 * Watches live subject events across ArkEvidence, ArkStateEngine, and (by default) ArkRegistry.
 * Returns an `unwatch` callback that stops all underlying subscriptions.
 */
export function watchSubject(params: StandaloneWatchSubjectParams): () => void {
  const {
    publicClient,
    addresses,
    subjectId,
    onEvent,
    onError,
    includeRegistryEvents = true,
    pollingInterval,
    poll,
  } = params;

  const registryAddress = getAddress(addresses.registry);
  const evidenceAddress = getAddress(addresses.evidence);
  const engineAddress = getAddress(addresses.stateEngine);

  const handleBatch = (contract: ArkContractName, logs: readonly RawLogInput[]): void => {
    const entries: ArkTimelineEntry[] = [];
    for (const log of logs) {
      const event = decodeArkLog(log, { contract });
      if (!event) continue;
      const entry = eventToTimelineEntry(event);
      if (entry) entries.push(entry);
    }
    entries.sort(compareTimelineEntries);
    for (const entry of entries) {
      onEvent(entry);
    }
  };

  const watchBase = {
    ...(onError ? { onError } : {}),
    ...(pollingInterval !== undefined ? { pollingInterval } : {}),
    ...(poll !== undefined ? { poll } : {}),
  };

  const unwatchers: Array<() => void> = [];

  unwatchers.push(
    publicClient.watchContractEvent({
      address: evidenceAddress,
      abi: arkEvidenceAbi,
      eventName: 'EvidenceSubmitted',
      args: { subjectId },
      onLogs: (logs) => handleBatch('ArkEvidence', logs as readonly RawLogInput[]),
      ...watchBase,
    }),
  );

  const engineEventNames = [
    'StateInitialized',
    'TransitionProposed',
    'TransitionChallenged',
    'ChallengeResolved',
    'ProposalExpired',
    'StateTransitioned',
  ] as const;

  for (const eventName of engineEventNames) {
    unwatchers.push(
      publicClient.watchContractEvent({
        address: engineAddress,
        abi: arkStateEngineAbi,
        eventName,
        args: { subjectId },
        onLogs: (logs) => handleBatch('ArkStateEngine', logs as readonly RawLogInput[]),
        ...watchBase,
      }),
    );
  }

  if (includeRegistryEvents) {
    const registryEventNames = [
      'SubjectCreated',
      'SubjectActiveSet',
      'SubjectPolicyMigrated',
      'SourceConfigured',
    ] as const;

    for (const eventName of registryEventNames) {
      unwatchers.push(
        publicClient.watchContractEvent({
          address: registryAddress,
          abi: arkRegistryAbi,
          eventName,
          args: { subjectId },
          onLogs: (logs) => handleBatch('ArkRegistry', logs as readonly RawLogInput[]),
          ...watchBase,
        }),
      );
    }
  }

  let stopped = false;
  return () => {
    if (stopped) return;
    stopped = true;
    for (const unwatch of unwatchers) {
      unwatch();
    }
  };
}

export interface TimelineProposalSummary {
  readonly proposalId: Hex;
  readonly proposer: Address;
  readonly policyId: Hex;
  readonly subjectVersion: bigint;
  readonly fromState: Hex;
  readonly toState: Hex;
  readonly evidenceRoot: Hex;
  readonly evidenceIds: readonly Hex[];
  readonly agreeing: number;
  readonly participants: number;
  readonly challengeDeadline: bigint;
  readonly expiresAt: bigint;
  readonly status: ProposalStatus;
  readonly expiryReason?: ExpiryReason;
  readonly challenges: readonly {
    readonly challenger: Address;
    readonly reasonHash: Hex;
    readonly resolveBy: bigint;
    readonly blockNumber: bigint;
    readonly transactionHash: Hash;
  }[];
  readonly resolutions: readonly {
    readonly resolver: Address;
    readonly challengeUpheld: boolean;
    readonly challengeDeadline: bigint;
    readonly expiresAt: bigint;
    readonly blockNumber: bigint;
    readonly transactionHash: Hash;
  }[];
}

export interface SubjectTimelineSummary {
  readonly subjectId: Hex | null;
  readonly creator: Address | null;
  readonly schemaId: Hex | null;
  readonly policyId: Hex | null;
  readonly active: boolean | null;
  readonly currentState: Hex | null;
  readonly version: bigint;
  readonly sources: ReadonlyMap<
    Hex,
    { readonly sourceId: Hex; readonly signer: Address; readonly active: boolean; readonly activeSince: bigint }
  >;
  readonly latestEvidenceBySource: ReadonlyMap<
    Hex,
    Extract<ArkTimelineEntry, { readonly kind: 'evidence_submitted' }>['args']
  >;
  readonly proposals: ReadonlyMap<Hex, TimelineProposalSummary>;
  readonly transitions: readonly Extract<ArkTimelineEntry, { readonly kind: 'state_transitioned' }>[];
}

/**
 * Pure reducer that reconstructs a subject's materialized state strictly from ordered timeline logs.
 */
export function summarizeTimeline(entries: readonly ArkTimelineEntry[]): SubjectTimelineSummary {
  const ordered = [...entries].sort(compareTimelineEntries);

  let subjectId: Hex | null = null;
  let creator: Address | null = null;
  let schemaId: Hex | null = null;
  let policyId: Hex | null = null;
  let active: boolean | null = null;
  let currentState: Hex | null = null;
  let version = 0n;

  const sources = new Map<
    Hex,
    { sourceId: Hex; signer: Address; active: boolean; activeSince: bigint }
  >();
  const latestEvidenceBySource = new Map<
    Hex,
    Extract<ArkTimelineEntry, { readonly kind: 'evidence_submitted' }>['args']
  >();
  const proposals = new Map<
    Hex,
    {
      proposalId: Hex;
      proposer: Address;
      policyId: Hex;
      subjectVersion: bigint;
      fromState: Hex;
      toState: Hex;
      evidenceRoot: Hex;
      evidenceIds: readonly Hex[];
      agreeing: number;
      participants: number;
      challengeDeadline: bigint;
      expiresAt: bigint;
      status: ProposalStatus;
      expiryReason?: ExpiryReason;
      challenges: Array<{
        challenger: Address;
        reasonHash: Hex;
        resolveBy: bigint;
        blockNumber: bigint;
        transactionHash: Hash;
      }>;
      resolutions: Array<{
        resolver: Address;
        challengeUpheld: boolean;
        challengeDeadline: bigint;
        expiresAt: bigint;
        blockNumber: bigint;
        transactionHash: Hash;
      }>;
    }
  >();
  const transitions: Array<Extract<ArkTimelineEntry, { readonly kind: 'state_transitioned' }>> = [];

  for (const entry of ordered) {
    if (subjectId === null) subjectId = entry.subjectId;
    switch (entry.kind) {
      case 'subject_created':
        creator = entry.args.creator;
        schemaId = entry.args.schemaId;
        policyId = entry.args.policyId;
        active = true;
        break;
      case 'subject_active_set':
        active = entry.args.active;
        break;
      case 'subject_policy_migrated':
        policyId = entry.args.toPolicyId;
        break;
      case 'source_configured':
        sources.set(entry.args.sourceId, {
          sourceId: entry.args.sourceId,
          signer: entry.args.signer,
          active: entry.args.active,
          activeSince: entry.args.activeSince,
        });
        break;
      case 'evidence_submitted':
        latestEvidenceBySource.set(entry.args.sourceId, entry.args);
        break;
      case 'state_initialized':
        if (currentState === null) {
          currentState = entry.args.initialState;
        }
        break;
      case 'transition_proposed':
        proposals.set(entry.args.proposalId, {
          proposalId: entry.args.proposalId,
          proposer: entry.args.proposer,
          policyId: entry.args.policyId,
          subjectVersion: entry.args.subjectVersion,
          fromState: entry.args.fromState,
          toState: entry.args.toState,
          evidenceRoot: entry.args.evidenceRoot,
          evidenceIds: entry.args.evidenceIds,
          agreeing: entry.args.agreeing,
          participants: entry.args.participants,
          challengeDeadline: entry.args.challengeDeadline,
          expiresAt: entry.args.expiresAt,
          status: ProposalStatus.Pending,
          challenges: [],
          resolutions: [],
        });
        break;
      case 'transition_challenged': {
        const p = proposals.get(entry.args.proposalId);
        if (p) {
          p.status = ProposalStatus.Challenged;
          p.challenges.push({
            challenger: entry.args.challenger,
            reasonHash: entry.args.reasonHash,
            resolveBy: entry.args.resolveBy,
            blockNumber: entry.blockNumber,
            transactionHash: entry.transactionHash,
          });
        }
        break;
      }
      case 'challenge_resolved': {
        const p = proposals.get(entry.args.proposalId);
        if (p) {
          p.status = entry.args.challengeUpheld ? ProposalStatus.Rejected : ProposalStatus.Pending;
          p.challengeDeadline = entry.args.challengeDeadline;
          p.expiresAt = entry.args.expiresAt;
          p.resolutions.push({
            resolver: entry.args.resolver,
            challengeUpheld: entry.args.challengeUpheld,
            challengeDeadline: entry.args.challengeDeadline,
            expiresAt: entry.args.expiresAt,
            blockNumber: entry.blockNumber,
            transactionHash: entry.transactionHash,
          });
        }
        break;
      }
      case 'proposal_expired': {
        const p = proposals.get(entry.args.proposalId);
        if (p) {
          p.status = ProposalStatus.Expired;
          p.expiryReason = entry.args.reason;
        }
        break;
      }
      case 'state_transitioned': {
        currentState = entry.args.newState;
        version = entry.args.version;
        transitions.push(entry);
        const p = proposals.get(entry.args.proposalId);
        if (p) {
          p.status = ProposalStatus.Finalized;
        }
        break;
      }
    }
  }

  return {
    subjectId,
    creator,
    schemaId,
    policyId,
    active,
    currentState,
    version,
    sources,
    latestEvidenceBySource,
    proposals,
    transitions,
  };
}
