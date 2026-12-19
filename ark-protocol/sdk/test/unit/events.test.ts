import {
  encodeAbiParameters,
  encodeEventTopics,
  getAbiItem,
  keccak256,
  toBytes,
  type Address,
  type Hash,
  type Hex,
} from 'viem';
import { describe, expect, it } from 'vitest';

import {
  ExpiryReason,
  ProposalStatus,
  arkEvidenceAbi,
  arkHubAbi,
  arkRegistryAbi,
  arkStateEngineAbi,
  compareTimelineEntries,
  decodeArkLog,
  decodeArkLogs,
  eventToTimelineEntry,
  summarizeTimeline,
  type ArkAddresses,
  type RawLogInput,
} from '../../src/index.js';

const ADDRESSES: ArkAddresses = {
  registry: '0x5FbDB2315678afecb367f032d93F642f64180aa3',
  evidence: '0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512',
  stateEngine: '0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0',
  hub: '0xCf7Ed3AccA5a467e9e704C703E8D87F634fB0Fc9',
};

const CREATOR = '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266' as Address;
const SIGNER = '0x70997970C51812dc3A010C7d01b50e0d17dc79C8' as Address;
const SUBJECT_ID = keccak256(toBytes('subject-1'));
const SOURCE_ID = keccak256(toBytes('monitor-1'));
const SCHEMA_ID = keccak256(toBytes('API_HEALTH_V1'));
const POLICY_ID = keccak256(toBytes('API_HEALTH_V1/policy/v1'));
const PROPOSAL_ID = keccak256(toBytes('proposal-1'));
const EVIDENCE_ID = keccak256(toBytes('evidence-1'));
const EVIDENCE_HASH = keccak256(toBytes('payload-1'));
const EVIDENCE_ROOT = keccak256(toBytes('root-1'));
const UNKNOWN = keccak256(toBytes('UNKNOWN'));
const OFFLINE = keccak256(toBytes('OFFLINE'));
const TX_HASH = keccak256(toBytes('tx-1')) as Hash;

function makeRawLog(params: {
  address: Address;
  topics: Hex[];
  data: Hex;
  blockNumber: bigint;
  logIndex: number;
}): RawLogInput {
  return {
    address: params.address,
    topics: params.topics as RawLogInput['topics'],
    data: params.data,
    blockNumber: params.blockNumber,
    blockHash: null,
    transactionHash: TX_HASH,
    transactionIndex: 0,
    logIndex: params.logIndex,
    removed: false,
  };
}

describe('event decoders and timeline reducer', () => {
  it('disambiguates shared OwnershipTransferred logs between ArkRegistry and ArkHub by address', () => {
    const topics = encodeEventTopics({
      abi: arkHubAbi,
      eventName: 'OwnershipTransferred',
      args: { previousOwner: CREATOR, newOwner: SIGNER },
    }) as Hex[];

    const regLog = makeRawLog({
      address: ADDRESSES.registry,
      topics,
      data: '0x',
      blockNumber: 1n,
      logIndex: 0,
    });
    const hubLog = makeRawLog({
      address: ADDRESSES.hub!,
      topics,
      data: '0x',
      blockNumber: 1n,
      logIndex: 1,
    });

    const decodedReg = decodeArkLog(regLog, { addresses: ADDRESSES });
    const decodedHub = decodeArkLog(hubLog, { addresses: ADDRESSES });

    expect(decodedReg?.contract).toBe('ArkRegistry');
    expect(decodedReg?.eventName).toBe('OwnershipTransferred');
    expect(decodedHub?.contract).toBe('ArkHub');
    expect(decodedHub?.eventName).toBe('OwnershipTransferred');
  });

  it('decodes subject lifecycle logs and summarizes them in block/logIndex order', () => {
    const createdEvent = getAbiItem({ abi: arkRegistryAbi, name: 'SubjectCreated' });
    const createdLog = makeRawLog({
      address: ADDRESSES.registry,
      topics: encodeEventTopics({
        abi: arkRegistryAbi,
        eventName: 'SubjectCreated',
        args: { subjectId: SUBJECT_ID, creator: CREATOR, policyId: POLICY_ID },
      }) as Hex[],
      data: encodeAbiParameters(
        createdEvent.inputs.filter((i) => !i.indexed),
        [SCHEMA_ID, keccak256(toBytes('salt')), keccak256(toBytes('meta'))],
      ),
      blockNumber: 5n,
      logIndex: 0,
    });

    const evidenceEvent = getAbiItem({ abi: arkEvidenceAbi, name: 'EvidenceSubmitted' });
    const evidenceLog = makeRawLog({
      address: ADDRESSES.evidence,
      topics: encodeEventTopics({
        abi: arkEvidenceAbi,
        eventName: 'EvidenceSubmitted',
        args: { evidenceId: EVIDENCE_ID, subjectId: SUBJECT_ID, sourceId: SOURCE_ID },
      }) as Hex[],
      data: encodeAbiParameters(
        evidenceEvent.inputs.filter((i) => !i.indexed),
        [SIGNER, OFFLINE, EVIDENCE_HASH, 100n, 400n, 100n],
      ),
      blockNumber: 6n,
      logIndex: 2,
    });

    const proposedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'TransitionProposed' });
    const proposedLog = makeRawLog({
      address: ADDRESSES.stateEngine,
      topics: encodeEventTopics({
        abi: arkStateEngineAbi,
        eventName: 'TransitionProposed',
        args: { proposalId: PROPOSAL_ID, subjectId: SUBJECT_ID, proposer: CREATOR },
      }) as Hex[],
      data: encodeAbiParameters(
        proposedEvent.inputs.filter((i) => !i.indexed),
        [POLICY_ID, 0n, UNKNOWN, OFFLINE, EVIDENCE_ROOT, [EVIDENCE_ID], 2, 3, 220n, 520n],
      ),
      blockNumber: 6n,
      logIndex: 3,
    });

    const challengedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'TransitionChallenged' });
    const challengedLog = makeRawLog({
      address: ADDRESSES.stateEngine,
      topics: encodeEventTopics({
        abi: arkStateEngineAbi,
        eventName: 'TransitionChallenged',
        args: { proposalId: PROPOSAL_ID, subjectId: SUBJECT_ID, challenger: SIGNER },
      }) as Hex[],
      data: encodeAbiParameters(
        challengedEvent.inputs.filter((i) => !i.indexed),
        [keccak256(toBytes('reason')), 3720n],
      ),
      blockNumber: 7n,
      logIndex: 0,
    });

    const resolvedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'ChallengeResolved' });
    const resolvedLog = makeRawLog({
      address: ADDRESSES.stateEngine,
      topics: encodeEventTopics({
        abi: arkStateEngineAbi,
        eventName: 'ChallengeResolved',
        args: { proposalId: PROPOSAL_ID, subjectId: SUBJECT_ID, resolver: CREATOR },
      }) as Hex[],
      data: encodeAbiParameters(
        resolvedEvent.inputs.filter((i) => !i.indexed),
        [false, 220n, 520n],
      ),
      blockNumber: 8n,
      logIndex: 0,
    });

    const transitionedEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'StateTransitioned' });
    const transitionedLog = makeRawLog({
      address: ADDRESSES.stateEngine,
      topics: encodeEventTopics({
        abi: arkStateEngineAbi,
        eventName: 'StateTransitioned',
        args: { subjectId: SUBJECT_ID, proposalId: PROPOSAL_ID, finalizer: CREATOR },
      }) as Hex[],
      data: encodeAbiParameters(
        transitionedEvent.inputs.filter((i) => !i.indexed),
        [UNKNOWN, OFFLINE, 1n, EVIDENCE_ROOT, [EVIDENCE_ID], 2, 3],
      ),
      blockNumber: 9n,
      logIndex: 1,
    });

    const expiredEvent = getAbiItem({ abi: arkStateEngineAbi, name: 'ProposalExpired' });
    const expiredProposalId = keccak256(toBytes('proposal-2'));
    const expiredLog = makeRawLog({
      address: ADDRESSES.stateEngine,
      topics: encodeEventTopics({
        abi: arkStateEngineAbi,
        eventName: 'ProposalExpired',
        args: { proposalId: expiredProposalId, subjectId: SUBJECT_ID },
      }) as Hex[],
      data: encodeAbiParameters(
        expiredEvent.inputs.filter((i) => !i.indexed),
        [ExpiryReason.Superseded],
      ),
      blockNumber: 10n,
      logIndex: 0,
    });

    // Feed out of order to verify sorting.
    const decoded = decodeArkLogs(
      [transitionedLog, challengedLog, createdLog, expiredLog, resolvedLog, proposedLog, evidenceLog],
      { addresses: ADDRESSES },
    );
    expect(decoded).toHaveLength(7);

    const timeline = decoded
      .map(eventToTimelineEntry)
      .filter((e): e is NonNullable<typeof e> => e !== null)
      .sort(compareTimelineEntries);

    expect(timeline.map((e) => e.kind)).toEqual([
      'subject_created',
      'evidence_submitted',
      'transition_proposed',
      'transition_challenged',
      'challenge_resolved',
      'state_transitioned',
      'proposal_expired',
    ]);

    const summary = summarizeTimeline(timeline);
    expect(summary.subjectId).toBe(SUBJECT_ID);
    expect(summary.creator).toBe(CREATOR);
    expect(summary.currentState).toBe(OFFLINE);
    expect(summary.version).toBe(1n);
    expect(summary.latestEvidenceBySource.get(SOURCE_ID)?.evidenceId).toBe(EVIDENCE_ID);
    expect(summary.proposals.get(PROPOSAL_ID)?.status).toBe(ProposalStatus.Finalized);
    expect(summary.proposals.get(PROPOSAL_ID)?.challenges).toHaveLength(1);
    expect(summary.proposals.get(PROPOSAL_ID)?.resolutions).toHaveLength(1);
    expect(summary.transitions).toHaveLength(1);
  });
});
