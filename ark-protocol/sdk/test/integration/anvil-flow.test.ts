import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  createPublicClient,
  createWalletClient,
  encodeAbiParameters,
  http,
  keccak256,
  toBytes,
  type Address,
  type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import {
  ArkContractError,
  ProposalStatus,
  computeEvidenceId,
  createArkClient,
  decodeArkError,
  hashEvidenceTypedData,
  isArkErrorName,
  loadManifest,
  signEvidence,
  summarizeTimeline,
  type ArkEvent,
  type ArkTimelineEntry,
} from '../../src/index.js';

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, '../../..');

const RESERVED_PORTS = new Set([8545, 8765, 5188]);

// Well-known Anvil default dev keys (mnemonic "test test ... junk"). LOCAL ANVIL ONLY.
const ANVIL_KEY_0 =
  '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80' as const;
const ANVIL_KEY_1 =
  '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d' as const;
const ANVIL_KEY_2 =
  '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a' as const;
const ANVIL_KEY_3 =
  '0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6' as const;

async function findFreePort(): Promise<number> {
  for (let attempt = 0; attempt < 25; attempt++) {
    const port = await new Promise<number>((resolvePort, rejectPort) => {
      const server = createServer();
      server.unref();
      server.on('error', rejectPort);
      server.listen(0, '127.0.0.1', () => {
        const addr = server.address();
        if (!addr || typeof addr === 'string') {
          server.close(() => rejectPort(new Error('Failed to bind ephemeral port')));
          return;
        }
        const chosen = addr.port;
        server.close((err) => (err ? rejectPort(err) : resolvePort(chosen)));
      });
    });
    if (!RESERVED_PORTS.has(port)) {
      return port;
    }
  }
  throw new Error('Could not find a free port outside reserved ports');
}

async function waitForAnvil(rpcUrl: string, timeoutMs = 15_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(rpcUrl, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_chainId', params: [] }),
      });
      if (res.ok) {
        const json = (await res.json()) as { result?: string };
        if (json.result === '0x7a69') return;
      }
    } catch {
      // Anvil still starting.
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`Anvil at ${rpcUrl} did not become ready within ${timeoutMs}ms`);
}

async function runCommand(cmd: string, args: string[], cwd: string): Promise<string> {
  return new Promise((resolveOut, rejectOut) => {
    const child = spawn(cmd, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (chunk: Buffer) => {
      stdout += chunk.toString('utf8');
    });
    child.stderr.on('data', (chunk: Buffer) => {
      stderr += chunk.toString('utf8');
    });
    child.on('error', rejectOut);
    child.on('close', (code) => {
      if (code === 0) {
        resolveOut(stdout);
      } else {
        rejectOut(
          new Error(
            `${cmd} ${args.join(' ')} exited with code ${code}\nstdout:\n${stdout}\nstderr:\n${stderr}`,
          ),
        );
      }
    });
  });
}

async function rpcCall(rpcUrl: string, method: string, params: unknown[] = []): Promise<unknown> {
  const res = await fetch(rpcUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const json = (await res.json()) as { result?: unknown; error?: { message: string } };
  if (json.error) {
    throw new Error(`RPC ${method} failed: ${json.error.message}`);
  }
  return json.result;
}

async function stopProcess(proc: ChildProcess | null): Promise<void> {
  if (!proc || proc.killed || proc.exitCode !== null) return;
  await new Promise<void>((resolveStop) => {
    const timer = setTimeout(() => {
      proc.kill('SIGKILL');
      resolveStop();
    }, 5_000);
    proc.once('exit', () => {
      clearTimeout(timer);
      resolveStop();
    });
    proc.kill('SIGTERM');
  });
}

function cleanupArtefacts(): void {
  const paths = [
    resolve(repoRoot, 'broadcast'),
    resolve(repoRoot, 'deployments/31337.json'),
    resolve(repoRoot, 'deployments/31337.pending.json'),
    resolve(repoRoot, 'deployments/31337.demo.pending.json'),
    resolve(repoRoot, 'cache'),
  ];
  for (const target of paths) {
    if (existsSync(target)) {
      rmSync(target, { recursive: true, force: true });
    }
  }
}

describe('Anvil end-to-end SDK integration', () => {
  let anvil: ChildProcess | null = null;
  let rpcUrl = '';

  beforeAll(async () => {
    const port = await findFreePort();
    rpcUrl = `http://127.0.0.1:${port}`;
    anvil = spawn('anvil', ['--host', '127.0.0.1', '--port', String(port), '--chain-id', '31337', '--silent'], {
      cwd: repoRoot,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    await waitForAnvil(rpcUrl);
    await runCommand('bash', ['script/deploy-local.sh', rpcUrl], repoRoot);
  });

  afterAll(async () => {
    await stopProcess(anvil);
    anvil = null;
    cleanupArtefacts();
  });

  it('runs the full evidence -> proposal -> challenge -> resolution -> finalize -> timeline flow', async () => {
    const manifestPath = resolve(repoRoot, 'deployments/31337.json');
    const loaded = loadManifest(readFileSync(manifestPath, 'utf8'));
    expect(loaded.status).toBe('local-anvil');
    expect(loaded.chainId).toBe(31337);
    expect(loaded.demo).toBeDefined();

    const demo = loaded.demo!;
    const relayerAccount = privateKeyToAccount(ANVIL_KEY_0);
    const monitorAccounts = [
      privateKeyToAccount(ANVIL_KEY_1),
      privateKeyToAccount(ANVIL_KEY_2),
      privateKeyToAccount(ANVIL_KEY_3),
    ] as const;

    const publicClient = createPublicClient({
      chain: foundry,
      transport: http(rpcUrl),
    });
    const walletClient = createWalletClient({
      chain: foundry,
      account: relayerAccount,
      transport: http(rpcUrl),
    });

    const ark = createArkClient({
      publicClient,
      walletClient,
      addresses: loaded.addresses,
    });

    // Verify reads against freshly deployed contracts.
    const hubModules = await ark.getHubModules();
    expect(hubModules.protocolVersion).toBe(1n);
    expect(hubModules.registry).toBe(loaded.addresses.registry);
    expect(hubModules.evidence).toBe(loaded.addresses.evidence);
    expect(hubModules.stateEngine).toBe(loaded.addresses.stateEngine);

    const bounds = await ark.getRegistryBounds();
    expect(bounds.maxStatesPerSchema).toBe(32n);
    expect(bounds.maxSourcesPerSubject).toBe(16n);
    expect(bounds.maxDuration).toBe(2_592_000n);

    const subject = await ark.getSubject(demo.subjectId);
    expect(subject.exists).toBe(true);
    expect(subject.active).toBe(true);
    expect(subject.policyId).toBe(demo.policyId);

    const policy = await ark.getPolicy(demo.policyId);
    expect(policy.exists).toBe(true);
    expect(policy.minAgreeing).toBe(2);
    expect(policy.minParticipants).toBe(2);

    const initialState = await ark.getState(demo.subjectId);
    expect(initialState.currentState).toBe(demo.states.UNKNOWN);
    expect(initialState.version).toBe(0n);
    expect(initialState.initialized).toBe(false);

    const eip712Domain = await ark.getEip712Domain();
    expect(eip712Domain).toEqual({
      name: 'ARK Protocol',
      version: '1',
      chainId: 31337n,
      verifyingContract: loaded.addresses.evidence,
    });

    // Advance chain time strictly past every source's activeSince.
    const sources = await ark.getSubjectSources(demo.subjectId);
    expect(sources).toHaveLength(3);
    const maxActiveSince = sources.reduce(
      (max, src) => (src.activeSince > max ? src.activeSince : max),
      0n,
    );
    const latestBlock = await publicClient.getBlock({ blockTag: 'latest' });
    const targetObsTime = maxActiveSince + 1n;
    if (latestBlock.timestamp < targetObsTime) {
      const delta = Number(targetObsTime - latestBlock.timestamp);
      await rpcCall(rpcUrl, 'evm_increaseTime', [delta]);
      await rpcCall(rpcUrl, 'evm_mine');
    } else {
      await rpcCall(rpcUrl, 'evm_mine');
    }

    const obsBlock = await publicClient.getBlock({ blockTag: 'latest' });
    const observedAt = obsBlock.timestamp;
    const validUntil = observedAt + BigInt(policy.evidenceTTL);

    // Start live watcher before emitting flow events.
    const watchedEvents: ArkTimelineEntry[] = [];
    const unwatch = ark.watchSubject({
      subjectId: demo.subjectId,
      includeRegistryEvents: false,
      pollingInterval: 100,
      onEvent: (entry) => watchedEvents.push(entry),
    });

    const emittedDuringFlow: ArkEvent[] = [];

    try {
      const OFFLINE = demo.states.OFFLINE!;
      const HEALTHY = demo.states.HEALTHY!;

      const monitorPlan = [
        { name: 'monitor-1', account: monitorAccounts[0], outcome: OFFLINE },
        { name: 'monitor-2', account: monitorAccounts[1], outcome: OFFLINE },
        { name: 'monitor-3', account: monitorAccounts[2], outcome: HEALTHY },
      ] as const;

      const submittedIds = new Map<Hex, Hex>();

      for (const item of monitorPlan) {
        const sourceId = demo.sources[item.name]!.sourceId;
        const evidenceHash = keccak256(
          encodeAbiParameters(
            [{ type: 'string' }, { type: 'bytes32' }, { type: 'bytes32' }, { type: 'uint64' }],
            ['ark-sdk-integration SIMULATED probe report', sourceId, item.outcome, observedAt],
          ),
        );

        const evidenceInput = {
          subjectId: demo.subjectId,
          sourceId,
          evidenceHash,
          outcome: item.outcome,
          observedAt,
          validUntil,
          nonce: observedAt,
        };

        const typedData = await ark.buildEvidenceTypedData(evidenceInput);
        const onChainDigest = await ark.hashEvidence(evidenceInput);
        expect(hashEvidenceTypedData(typedData)).toBe(onChainDigest);

        const signed = await signEvidence(item.account, typedData);
        const derivedId = computeEvidenceId({ typedData, signer: item.account.address });
        expect(signed.evidenceId).toBe(derivedId);

        const tx = await ark.submitEvidence(signed);
        const { receipt, events } = await tx.wait();
        expect(receipt.status).toBe('success');
        emittedDuringFlow.push(...events);

        const evEvent = events.find((e) => e.eventName === 'EvidenceSubmitted');
        expect(evEvent).toBeDefined();
        if (evEvent?.eventName === 'EvidenceSubmitted') {
          expect(evEvent.args.evidenceId).toBe(derivedId);
          expect(evEvent.args.signer).toBe(item.account.address);
          expect(evEvent.args.outcome).toBe(item.outcome);
        }

        const latestId = await ark.getLatestEvidenceId(demo.subjectId, sourceId);
        expect(latestId).toBe(derivedId);

        const stored = await ark.getEvidence(derivedId);
        expect(stored.exists).toBe(true);
        expect(stored.outcome).toBe(item.outcome);
        expect(stored.nonce).toBe(observedAt);

        submittedIds.set(sourceId, derivedId);
      }

      const latestBySubject = await ark.getLatestEvidenceBySubject(demo.subjectId);
      expect(latestBySubject).toHaveLength(3);
      for (const row of latestBySubject) {
        expect(row.evidenceId).toBe(submittedIds.get(row.source.sourceId));
      }

      // Proposing HEALTHY must fail with InsufficientQuorum(1, 2).
      let healthyError: unknown = null;
      try {
        await ark.proposeTransition({ subjectId: demo.subjectId, toState: HEALTHY });
      } catch (err) {
        healthyError = err;
      }
      expect(healthyError).toBeInstanceOf(ArkContractError);
      const decodedHealthy = decodeArkError(healthyError);
      expect(isArkErrorName(decodedHealthy, 'InsufficientQuorum')).toBe(true);
      if (isArkErrorName(decodedHealthy, 'InsufficientQuorum')) {
        expect(decodedHealthy.args).toEqual({ agreeing: 1n, required: 2n });
      }

      // Propose OFFLINE (2 of 3 agree = 6666 bps >= 6000 bps).
      const proposeTx = await ark.proposeTransition({ subjectId: demo.subjectId, toState: OFFLINE });
      const proposeRes = await proposeTx.wait();
      expect(proposeRes.receipt.status).toBe('success');
      emittedDuringFlow.push(...proposeRes.events);

      const proposedEvent = proposeRes.events.find((e) => e.eventName === 'TransitionProposed');
      expect(proposedEvent).toBeDefined();
      if (!proposedEvent || proposedEvent.eventName !== 'TransitionProposed') {
        throw new Error('Missing TransitionProposed event');
      }
      const proposalId = proposedEvent.args.proposalId;

      const proposal = await ark.getProposal(proposalId);
      expect(proposal.status).toBe(ProposalStatus.Pending);
      expect(proposal.toState).toBe(OFFLINE);
      expect(proposal.agreeing).toBe(2);
      expect(proposal.participants).toBe(3);

      // Monitor-1 challenges (active source signer, distinct from resolver account 0).
      const reasonHash = keccak256(toBytes('simulated-dispute-check'));
      const challengeTx = await ark.challenge(
        { proposalId, reasonHash },
        { account: monitorAccounts[0] },
      );
      const challengeRes = await challengeTx.wait();
      expect(challengeRes.receipt.status).toBe('success');
      emittedDuringFlow.push(...challengeRes.events);
      expect((await ark.getProposal(proposalId)).status).toBe(ProposalStatus.Challenged);

      // Resolver (account 0) dismisses the challenge.
      const dismissTx = await ark.dismissChallenge(proposalId);
      const dismissRes = await dismissTx.wait();
      expect(dismissRes.receipt.status).toBe('success');
      emittedDuringFlow.push(...dismissRes.events);
      expect((await ark.getProposal(proposalId)).status).toBe(ProposalStatus.Pending);

      // Advance Anvil time to challengeDeadline and finalize.
      const updatedProposal = await ark.getProposal(proposalId);
      const beforeFinalize = await publicClient.getBlock({ blockTag: 'latest' });
      const deltaToDeadline = Number(updatedProposal.challengeDeadline - beforeFinalize.timestamp);
      if (deltaToDeadline > 0) {
        await rpcCall(rpcUrl, 'evm_increaseTime', [deltaToDeadline]);
      }
      await rpcCall(rpcUrl, 'evm_mine');

      const finalizeTx = await ark.finalize(proposalId);
      const finalizeRes = await finalizeTx.wait();
      expect(finalizeRes.receipt.status).toBe('success');
      emittedDuringFlow.push(...finalizeRes.events);

      const finalState = await ark.getState(demo.subjectId);
      expect(finalState.currentState).toBe(OFFLINE);
      expect(finalState.version).toBe(1n);
      expect(finalState.initialized).toBe(true);
      expect(finalState.lastTransitionId).toBe(proposalId);

      // Rebuild timeline purely from logs and assert exact match with emitted events.
      const fullTimeline = await ark.getTimeline({ subjectId: demo.subjectId, fromBlock: 0n });
      expect(fullTimeline.map((e) => e.kind)).toEqual([
        'subject_created',
        'source_configured',
        'source_configured',
        'source_configured',
        'evidence_submitted',
        'evidence_submitted',
        'evidence_submitted',
        'state_initialized',
        'transition_proposed',
        'transition_challenged',
        'challenge_resolved',
        'state_transitioned',
      ]);

      // Verify strict monotonic (blockNumber, logIndex) ordering.
      for (let i = 1; i < fullTimeline.length; i++) {
        const prev = fullTimeline[i - 1]!;
        const curr = fullTimeline[i]!;
        const ordered =
          prev.blockNumber < curr.blockNumber ||
          (prev.blockNumber === curr.blockNumber && prev.logIndex < curr.logIndex);
        expect(ordered).toBe(true);
      }

      // Non-registry portion of timeline must match the exact events emitted during our flow.
      const flowTimeline = await ark.getTimeline({
        subjectId: demo.subjectId,
        fromBlock: 0n,
        includeRegistryEvents: false,
      });
      expect(flowTimeline).toHaveLength(emittedDuringFlow.length);
      for (let i = 0; i < emittedDuringFlow.length; i++) {
        expect(flowTimeline[i]!.eventName).toBe(emittedDuringFlow[i]!.eventName);
        expect(flowTimeline[i]!.transactionHash).toBe(emittedDuringFlow[i]!.transactionHash);
        expect(flowTimeline[i]!.logIndex).toBe(emittedDuringFlow[i]!.logIndex);
        expect(flowTimeline[i]!.args).toEqual(emittedDuringFlow[i]!.args);
      }

      const summary = summarizeTimeline(fullTimeline);
      expect(summary.currentState).toBe(OFFLINE);
      expect(summary.version).toBe(1n);
      expect(summary.proposals.get(proposalId)?.status).toBe(ProposalStatus.Finalized);
      expect(summary.proposals.get(proposalId)?.challenges).toHaveLength(1);
      expect(summary.proposals.get(proposalId)?.resolutions).toHaveLength(1);

      // Give polling watcher a brief moment to catch up and assert it received live events.
      await new Promise((r) => setTimeout(r, 300));
      expect(watchedEvents.length).toBeGreaterThan(0);
    } finally {
      unwatch();
    }
  });
});
