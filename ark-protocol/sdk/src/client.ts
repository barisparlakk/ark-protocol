import {
  getAddress,
  type Abi,
  type Address,
  type Hash,
  type Hex,
} from 'viem';

import {
  arkEvidenceAbi,
  arkHubAbi,
  arkRegistryAbi,
  arkStateEngineAbi,
} from './abi/index.js';
import { wrapArkContractError } from './errors.js';
import {
  decodeArkLogs,
  getTimeline as fetchTimeline,
  watchSubject as startWatchSubject,
  type ArkEvent,
  type ArkTimelineEntry,
  type GetTimelineParams,
  type RawLogInput,
  type WatchSubjectParams,
} from './events.js';
import {
  buildEvidenceTypedData as buildTypedData,
  computeEvidenceId as deriveEvidenceId,
  normalizeEvidenceMessage,
  normalizeSignatureV,
  resolveEip712Domain,
  signEvidence as signEvidencePayload,
  type EvidenceSigner,
  type EvidenceTypedData,
  type SignedEvidence,
} from './evidence.js';
import type {
  ArkAddresses,
  ArkClientOptions,
  ArkEip712Domain,
  ArkWriteOptions,
  ArkWriteResult,
  EvidenceInput,
  EvidenceRecord,
  HubModules,
  LatestEvidenceResult,
  PolicyConfigInput,
  PolicyRecord,
  ProposalRecord,
  ProposalStatus,
  RegistryBounds,
  SchemaRecord,
  SourceInfo,
  SourceRecord,
  StateRecord,
  SubjectRecord,
  SubjectSourceEvidence,
  WaitForReceiptOptions,
} from './types.js';

export class ArkClientConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ArkClientConfigError';
  }
}

export type SubmitEvidenceParams =
  | SignedEvidence
  | (EvidenceInput & { readonly signature: Hex });

export interface ArkClient {
  readonly addresses: ArkAddresses;

  // Registry reads
  getSchema(schemaId: Hex): Promise<SchemaRecord>;
  getSchemaStates(schemaId: Hex): Promise<readonly Hex[]>;
  isValidState(schemaId: Hex, stateId: Hex): Promise<boolean>;
  initialState(schemaId: Hex): Promise<Hex>;
  getPolicy(policyId: Hex): Promise<PolicyRecord>;
  getPolicySuccessor(policyId: Hex): Promise<Hex>;
  getSubject(subjectId: Hex): Promise<SubjectRecord>;
  getSource(subjectId: Hex, sourceId: Hex): Promise<SourceRecord>;
  getSubjectSources(subjectId: Hex): Promise<readonly SourceInfo[]>;
  getSourceOfSigner(subjectId: Hex, signer: Address): Promise<Hex>;
  isAuthorizedSource(subjectId: Hex, sourceId: Hex, signer: Address): Promise<boolean>;
  computeSubjectId(creator: Address, salt: Hex): Promise<Hex>;
  getRegistryOwner(): Promise<Address>;
  getRegistryPendingOwner(): Promise<Address>;
  getRegistryBounds(): Promise<RegistryBounds>;

  // Evidence reads & EIP-712 helpers
  getEvidence(evidenceId: Hex): Promise<EvidenceRecord>;
  getLatestEvidenceId(subjectId: Hex, sourceId: Hex): Promise<Hex>;
  getLatestEvidence(subjectId: Hex, sourceId: Hex): Promise<LatestEvidenceResult>;
  getLatestEvidenceBySubject(subjectId: Hex): Promise<readonly SubjectSourceEvidence[]>;
  hashEvidence(evidence: EvidenceInput): Promise<Hex>;
  getDomainSeparator(): Promise<Hex>;
  getEip712Domain(): Promise<ArkEip712Domain>;
  buildEvidenceTypedData(evidence: EvidenceInput): Promise<EvidenceTypedData>;
  signEvidence(account: EvidenceSigner, evidence: EvidenceInput): Promise<SignedEvidence>;
  computeEvidenceId(evidence: EvidenceInput, signer: Address): Promise<Hex>;

  // StateEngine reads
  getState(subjectId: Hex): Promise<StateRecord>;
  getProposal(proposalId: Hex): Promise<ProposalRecord>;
  getVerifierGasLimit(): Promise<bigint>;

  // Hub reads (require addresses.hub)
  getHubModules(): Promise<HubModules>;
  getHubOwner(): Promise<Address>;
  getHubPendingOwner(): Promise<Address>;

  // Registry writes
  registerSchema(
    params: { readonly schemaId: Hex; readonly stateIds: readonly Hex[]; readonly initialState: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  registerPolicy(
    params: { readonly policyId: Hex; readonly config: PolicyConfigInput },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  createSubject(
    params: { readonly salt: Hex; readonly policyId: Hex; readonly metadataHash: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  /** Alias for `createSubject`. */
  registerSubject(
    params: { readonly salt: Hex; readonly policyId: Hex; readonly metadataHash: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  setSubjectActive(
    params: { readonly subjectId: Hex; readonly active: boolean },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  migrateSubjectPolicy(
    params: { readonly subjectId: Hex; readonly newPolicyId: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  configureSource(
    params: {
      readonly subjectId: Hex;
      readonly sourceId: Hex;
      readonly signer: Address;
      readonly active: boolean;
    },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  transferRegistryOwnership(
    newOwner: Address,
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  acceptRegistryOwnership(options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;

  // Evidence writes
  submitEvidence(
    params: SubmitEvidenceParams,
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;

  // StateEngine writes
  initializeSubject(subjectId: Hex, options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;
  proposeTransition(
    params: { readonly subjectId: Hex; readonly toState: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  challenge(
    params: { readonly proposalId: Hex; readonly reasonHash: Hex },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  upholdChallenge(proposalId: Hex, options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;
  dismissChallenge(proposalId: Hex, options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;
  finalize(proposalId: Hex, options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;
  expireProposal(proposalId: Hex, options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;

  // Hub writes (require addresses.hub)
  setHubModules(
    params: {
      readonly registry: Address;
      readonly evidence: Address;
      readonly stateEngine: Address;
    },
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  transferHubOwnership(
    newOwner: Address,
    options?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>>;
  acceptHubOwnership(options?: ArkWriteOptions): Promise<ArkWriteResult<ArkEvent>>;

  // Timeline & live watching
  getTimeline(params: GetTimelineParams): Promise<ArkTimelineEntry[]>;
  watchSubject(params: WatchSubjectParams): () => void;
}

function isSignedEvidence(params: SubmitEvidenceParams): params is SignedEvidence {
  return 'evidence' in params && 'typedData' in params;
}

export function createArkClient(options: ArkClientOptions): ArkClient {
  const { publicClient, walletClient } = options;

  const addresses: ArkAddresses = {
    registry: getAddress(options.addresses.registry),
    evidence: getAddress(options.addresses.evidence),
    stateEngine: getAddress(options.addresses.stateEngine),
    ...(options.addresses.hub !== undefined ? { hub: getAddress(options.addresses.hub) } : {}),
  };

  function requireHubAddress(): Address {
    if (!addresses.hub) {
      throw new ArkClientConfigError(
        'ArkHub address is not configured in client addresses.hub.',
      );
    }
    return addresses.hub;
  }

  async function readCall<T>(fn: () => Promise<T>): Promise<T> {
    try {
      return await fn();
    } catch (error) {
      wrapArkContractError(error);
    }
  }

  async function writeCall(
    params: {
      readonly address: Address;
      readonly abi: Abi;
      readonly functionName: string;
      readonly args?: readonly unknown[];
    },
    writeOptions?: ArkWriteOptions,
  ): Promise<ArkWriteResult<ArkEvent>> {
    if (!walletClient) {
      throw new ArkClientConfigError('A walletClient is required to execute write operations.');
    }
    const account = writeOptions?.account ?? walletClient.account;
    if (!account) {
      throw new ArkClientConfigError(
        'An account must be configured on walletClient or provided in write options.',
      );
    }

    const chain =
      writeOptions?.chain !== undefined ? writeOptions.chain : (walletClient.chain ?? null);

    let hash: Hash;
    try {
      const { request } = await publicClient.simulateContract({
        address: params.address,
        abi: params.abi,
        functionName: params.functionName,
        args: params.args,
        account,
        ...(writeOptions?.gas !== undefined ? { gas: writeOptions.gas } : {}),
        ...(writeOptions?.nonce !== undefined ? { nonce: writeOptions.nonce } : {}),
      });

      hash = await walletClient.writeContract({
        ...request,
        account,
        chain,
      });
    } catch (error) {
      wrapArkContractError(error);
    }

    return {
      hash,
      wait: async (waitOptions?: WaitForReceiptOptions) => {
        const receipt = await publicClient.waitForTransactionReceipt({
          hash,
          ...waitOptions,
        });
        const events = decodeArkLogs(receipt.logs as readonly RawLogInput[], { addresses });
        return { receipt, events };
      },
    };
  }

  const createSubject: ArkClient['createSubject'] = (params, writeOptions) =>
    writeCall(
      {
        address: addresses.registry,
        abi: arkRegistryAbi,
        functionName: 'createSubject',
        args: [params.salt, params.policyId, params.metadataHash],
      },
      writeOptions,
    );

  return {
    addresses,

    // --------------------------------------------------------- Registry reads

    getSchema(schemaId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSchema',
          args: [schemaId],
        }),
      );
    },

    getSchemaStates(schemaId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSchemaStates',
          args: [schemaId],
        }),
      );
    },

    isValidState(schemaId, stateId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'isValidState',
          args: [schemaId, stateId],
        }),
      );
    },

    initialState(schemaId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'initialState',
          args: [schemaId],
        }),
      );
    },

    getPolicy(policyId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getPolicy',
          args: [policyId],
        }),
      );
    },

    getPolicySuccessor(policyId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'policySuccessor',
          args: [policyId],
        }),
      );
    },

    getSubject(subjectId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSubject',
          args: [subjectId],
        }),
      );
    },

    getSource(subjectId, sourceId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSource',
          args: [subjectId, sourceId],
        }),
      );
    },

    getSubjectSources(subjectId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSubjectSources',
          args: [subjectId],
        }),
      );
    },

    getSourceOfSigner(subjectId, signer) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'sourceOfSigner',
          args: [subjectId, getAddress(signer)],
        }),
      );
    },

    isAuthorizedSource(subjectId, sourceId, signer) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'isAuthorizedSource',
          args: [subjectId, sourceId, getAddress(signer)],
        }),
      );
    },

    computeSubjectId(creator, salt) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'computeSubjectId',
          args: [getAddress(creator), salt],
        }),
      );
    },

    getRegistryOwner() {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'owner',
        }),
      );
    },

    getRegistryPendingOwner() {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'pendingOwner',
        }),
      );
    },

    async getRegistryBounds() {
      const [maxStatesPerSchema, maxSourcesPerSubject, maxDuration] = await readCall(() =>
        Promise.all([
          publicClient.readContract({
            address: addresses.registry,
            abi: arkRegistryAbi,
            functionName: 'MAX_STATES_PER_SCHEMA',
          }),
          publicClient.readContract({
            address: addresses.registry,
            abi: arkRegistryAbi,
            functionName: 'MAX_SOURCES_PER_SUBJECT',
          }),
          publicClient.readContract({
            address: addresses.registry,
            abi: arkRegistryAbi,
            functionName: 'MAX_DURATION',
          }),
        ]),
      );
      return { maxStatesPerSchema, maxSourcesPerSubject, maxDuration };
    },

    // --------------------------------------------------------- Evidence reads

    getEvidence(evidenceId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'getEvidence',
          args: [evidenceId],
        }),
      );
    },

    getLatestEvidenceId(subjectId, sourceId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'latestEvidenceId',
          args: [subjectId, sourceId],
        }),
      );
    },

    async getLatestEvidence(subjectId, sourceId) {
      const [evidenceId, record] = await readCall(() =>
        publicClient.readContract({
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'getLatestEvidence',
          args: [subjectId, sourceId],
        }),
      );
      return { evidenceId, record };
    },

    async getLatestEvidenceBySubject(subjectId) {
      const sources = await readCall(() =>
        publicClient.readContract({
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'getSubjectSources',
          args: [subjectId],
        }),
      );
      return readCall(() =>
        Promise.all(
          sources.map(async (source) => {
            const [evidenceId, record] = await publicClient.readContract({
              address: addresses.evidence,
              abi: arkEvidenceAbi,
              functionName: 'getLatestEvidence',
              args: [subjectId, source.sourceId],
            });
            return { source, evidenceId, record };
          }),
        ),
      );
    },

    hashEvidence(evidence) {
      const msg = normalizeEvidenceMessage(evidence);
      return readCall(() =>
        publicClient.readContract({
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'hashEvidence',
          args: [
            msg.subjectId,
            msg.sourceId,
            msg.evidenceHash,
            msg.outcome,
            msg.observedAt,
            msg.validUntil,
            msg.nonce,
          ],
        }),
      );
    },

    getDomainSeparator() {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'domainSeparator',
        }),
      );
    },

    getEip712Domain() {
      return resolveEip712Domain({
        publicClient,
        evidenceAddress: addresses.evidence,
      });
    },

    buildEvidenceTypedData(evidence) {
      return buildTypedData({
        publicClient,
        evidenceAddress: addresses.evidence,
        evidence,
      });
    },

    signEvidence(account, evidence) {
      return signEvidencePayload(account, {
        publicClient,
        evidenceAddress: addresses.evidence,
        evidence,
      });
    },

    async computeEvidenceId(evidence, signer) {
      const typedData = await buildTypedData({
        publicClient,
        evidenceAddress: addresses.evidence,
        evidence,
      });
      return deriveEvidenceId({ typedData, signer });
    },

    // ------------------------------------------------------ StateEngine reads

    getState(subjectId) {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'getState',
          args: [subjectId],
        }),
      );
    },

    async getProposal(proposalId) {
      const raw = await readCall(() =>
        publicClient.readContract({
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'getProposal',
          args: [proposalId],
        }),
      );
      return {
        ...raw,
        status: raw.status as ProposalStatus,
      };
    },

    getVerifierGasLimit() {
      return readCall(() =>
        publicClient.readContract({
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'VERIFIER_GAS_LIMIT',
        }),
      );
    },

    // -------------------------------------------------------------- Hub reads

    async getHubModules() {
      const hub = requireHubAddress();
      const [registry, evidence, stateEngine, protocolVersion] = await readCall(() =>
        Promise.all([
          publicClient.readContract({
            address: hub,
            abi: arkHubAbi,
            functionName: 'registry',
          }),
          publicClient.readContract({
            address: hub,
            abi: arkHubAbi,
            functionName: 'evidence',
          }),
          publicClient.readContract({
            address: hub,
            abi: arkHubAbi,
            functionName: 'stateEngine',
          }),
          publicClient.readContract({
            address: hub,
            abi: arkHubAbi,
            functionName: 'PROTOCOL_VERSION',
          }),
        ]),
      );
      return { registry, evidence, stateEngine, protocolVersion };
    },

    getHubOwner() {
      const hub = requireHubAddress();
      return readCall(() =>
        publicClient.readContract({
          address: hub,
          abi: arkHubAbi,
          functionName: 'owner',
        }),
      );
    },

    getHubPendingOwner() {
      const hub = requireHubAddress();
      return readCall(() =>
        publicClient.readContract({
          address: hub,
          abi: arkHubAbi,
          functionName: 'pendingOwner',
        }),
      );
    },

    // -------------------------------------------------------- Registry writes

    registerSchema(params, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'registerSchema',
          args: [params.schemaId, params.stateIds, params.initialState],
        },
        writeOptions,
      );
    },

    registerPolicy(params, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'registerPolicy',
          args: [
            params.policyId,
            {
              schemaId: params.config.schemaId,
              previousPolicyId: params.config.previousPolicyId,
              minParticipants: params.config.minParticipants,
              minAgreeing: params.config.minAgreeing,
              minAgreementBps: params.config.minAgreementBps,
              minParticipationBps: params.config.minParticipationBps,
              evidenceTTL: params.config.evidenceTTL,
              challengePeriod: params.config.challengePeriod,
              resolutionTimeout: params.config.resolutionTimeout,
              verifier: getAddress(params.config.verifier),
              resolver: getAddress(params.config.resolver),
            },
          ],
        },
        writeOptions,
      );
    },

    createSubject,
    registerSubject: createSubject,

    setSubjectActive(params, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'setSubjectActive',
          args: [params.subjectId, params.active],
        },
        writeOptions,
      );
    },

    migrateSubjectPolicy(params, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'migrateSubjectPolicy',
          args: [params.subjectId, params.newPolicyId],
        },
        writeOptions,
      );
    },

    configureSource(params, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'configureSource',
          args: [params.subjectId, params.sourceId, getAddress(params.signer), params.active],
        },
        writeOptions,
      );
    },

    transferRegistryOwnership(newOwner, writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'transferOwnership',
          args: [getAddress(newOwner)],
        },
        writeOptions,
      );
    },

    acceptRegistryOwnership(writeOptions) {
      return writeCall(
        {
          address: addresses.registry,
          abi: arkRegistryAbi,
          functionName: 'acceptOwnership',
        },
        writeOptions,
      );
    },

    // -------------------------------------------------------- Evidence writes

    submitEvidence(params, writeOptions) {
      const rawMessage: EvidenceInput = isSignedEvidence(params) ? params.evidence : params;
      const msg = normalizeEvidenceMessage(rawMessage);
      const signature = normalizeSignatureV(params.signature);

      return writeCall(
        {
          address: addresses.evidence,
          abi: arkEvidenceAbi,
          functionName: 'submitEvidence',
          args: [
            msg.subjectId,
            msg.sourceId,
            msg.evidenceHash,
            msg.outcome,
            msg.observedAt,
            msg.validUntil,
            msg.nonce,
            signature,
          ],
        },
        writeOptions,
      );
    },

    // ----------------------------------------------------- StateEngine writes

    initializeSubject(subjectId, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'initializeSubject',
          args: [subjectId],
        },
        writeOptions,
      );
    },

    proposeTransition(params, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'proposeTransition',
          args: [params.subjectId, params.toState],
        },
        writeOptions,
      );
    },

    challenge(params, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'challenge',
          args: [params.proposalId, params.reasonHash],
        },
        writeOptions,
      );
    },

    upholdChallenge(proposalId, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'upholdChallenge',
          args: [proposalId],
        },
        writeOptions,
      );
    },

    dismissChallenge(proposalId, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'dismissChallenge',
          args: [proposalId],
        },
        writeOptions,
      );
    },

    finalize(proposalId, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'finalize',
          args: [proposalId],
        },
        writeOptions,
      );
    },

    expireProposal(proposalId, writeOptions) {
      return writeCall(
        {
          address: addresses.stateEngine,
          abi: arkStateEngineAbi,
          functionName: 'expireProposal',
          args: [proposalId],
        },
        writeOptions,
      );
    },

    // ------------------------------------------------------------- Hub writes

    setHubModules(params, writeOptions) {
      const hub = requireHubAddress();
      return writeCall(
        {
          address: hub,
          abi: arkHubAbi,
          functionName: 'setModules',
          args: [
            getAddress(params.registry),
            getAddress(params.evidence),
            getAddress(params.stateEngine),
          ],
        },
        writeOptions,
      );
    },

    transferHubOwnership(newOwner, writeOptions) {
      const hub = requireHubAddress();
      return writeCall(
        {
          address: hub,
          abi: arkHubAbi,
          functionName: 'transferOwnership',
          args: [getAddress(newOwner)],
        },
        writeOptions,
      );
    },

    acceptHubOwnership(writeOptions) {
      const hub = requireHubAddress();
      return writeCall(
        {
          address: hub,
          abi: arkHubAbi,
          functionName: 'acceptOwnership',
        },
        writeOptions,
      );
    },

    // ----------------------------------------------------- Timeline & watcher

    getTimeline(params) {
      return fetchTimeline({
        publicClient,
        addresses,
        ...params,
      });
    },

    watchSubject(params) {
      return startWatchSubject({
        publicClient,
        addresses,
        ...params,
      });
    },
  };
}
