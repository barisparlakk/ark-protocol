/**
 * LOCAL ANVIL ONLY — SIMULATED API health monitoring demo using @ark-protocol/sdk.
 *
 * Keys used here are Anvil's well-known default development keys (mnemonic "test test ... junk").
 * They are public, hold no real funds, and must NEVER be used on any public network.
 * This script refuses to run unless the target RPC reports chain id 31337.
 *
 * Usage:
 *   pnpm --filter examples start
 *     (automatically starts a fresh local Anvil on a free port, runs script/deploy-local.sh,
 *      executes the full demo flow, prints the timeline, and cleans up Anvil + throwaway artefacts)
 *
 *   ARK_RPC_URL=http://127.0.0.1:8545 pnpm --filter examples start
 *     (connects to an already-running local Anvil prepared by script/deploy-local.sh)
 */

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
  type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';

import {
  EXPIRY_REASON_LABELS,
  PROPOSAL_STATUS_LABELS,
  computeEvidenceId,
  createArkClient,
  decodeArkError,
  isArkErrorName,
  loadManifest,
  signEvidence,
  type ArkTimelineEntry,
} from '@ark-protocol/sdk';

const here = dirname(fileURLToPath(import.meta.url));
// Works whether executed from examples/ (ts) or examples/dist/ (js).
const repoRoot = existsSync(resolve(here, '../script/deploy-local.sh'))
  ? resolve(here, '..')
  : resolve(here, '../..');

const RESERVED_PORTS = new Set([8545, 8765, 5188]);

// Well-known Anvil default dev keys (LOCAL ANVIL ONLY).
const ANVIL_DEV_RELAYER_KEY =
  '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80' as const;
const ANVIL_DEV_MONITOR_KEYS = {
  'monitor-1': '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d',
  'monitor-2': '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a',
  'monitor-3': '0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6',
} as const;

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
    if (!RESERVED_PORTS.has(port)) return port;
  }
  throw new Error('Could not allocate an ephemeral port');
}

async function rpcCall(rpcUrl: string, method: string, params: unknown[] = []): Promise<unknown> {
  const res = await fetch(rpcUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const json = (await res.json()) as { result?: unknown; error?: { message: string } };
  if (json.error) throw new Error(`RPC ${method} failed: ${json.error.message}`);
  return json.result;
}

async function waitForAnvil(rpcUrl: string, timeoutMs = 15_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const chainIdHex = await rpcCall(rpcUrl, 'eth_chainId');
      if (chainIdHex === '0x7a69') return;
    } catch {
      // Waiting for Anvil startup.
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`Anvil at ${rpcUrl} did not become ready within ${timeoutMs}ms`);
}

async function runDeployLocal(rpcUrl: string): Promise<void> {
  await new Promise<void>((resolveDone, rejectDone) => {
    const child = spawn('bash', ['script/deploy-local.sh', rpcUrl], {
      cwd: repoRoot,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stderr = '';
    child.stderr.on('data', (chunk: Buffer) => {
      stderr += chunk.toString('utf8');
    });
    child.on('error', rejectDone);
    child.on('close', (code) => {
      if (code === 0) resolveDone();
      else rejectDone(new Error(`script/deploy-local.sh exited with code ${code}\n${stderr}`));
    });
  });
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

function cleanupManagedArtefacts(): void {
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

function formatTimelineEntry(
  entry: ArkTimelineEntry,
  stateLabels: ReadonlyMap<Hex, string>,
  sourceLabels: ReadonlyMap<Hex, string>,
): string {
  const loc = `[block ${entry.blockNumber.toString()} log ${entry.logIndex}]`;
  const stateOf = (id: Hex): string => stateLabels.get(id) ?? id.slice(0, 10);
  const sourceOf = (id: Hex): string => sourceLabels.get(id) ?? id.slice(0, 10);

  switch (entry.kind) {
    case 'subject_created':
      return `${loc} SubjectCreated creator=${entry.args.creator} policyId=${entry.args.policyId.slice(0, 10)}...`;
    case 'subject_active_set':
      return `${loc} SubjectActiveSet active=${entry.args.active}`;
    case 'subject_policy_migrated':
      return `${loc} SubjectPolicyMigrated ${entry.args.fromPolicyId.slice(0, 10)}... -> ${entry.args.toPolicyId.slice(0, 10)}...`;
    case 'source_configured':
      return `${loc} SourceConfigured source=${sourceOf(entry.args.sourceId)} signer=${entry.args.signer} active=${entry.args.active}`;
    case 'evidence_submitted':
      return `${loc} EvidenceSubmitted source=${sourceOf(entry.args.sourceId)} outcome=${stateOf(entry.args.outcome)} evidenceId=${entry.args.evidenceId.slice(0, 10)}... observedAt=${entry.args.observedAt.toString()}`;
    case 'state_initialized':
      return `${loc} StateInitialized initialState=${stateOf(entry.args.initialState)}`;
    case 'transition_proposed':
      return `${loc} TransitionProposed ${stateOf(entry.args.fromState)} -> ${stateOf(entry.args.toState)} (${entry.args.agreeing}/${entry.args.participants} agreeing) proposalId=${entry.args.proposalId.slice(0, 10)}...`;
    case 'transition_challenged':
      return `${loc} TransitionChallenged challenger=${entry.args.challenger} proposalId=${entry.args.proposalId.slice(0, 10)}...`;
    case 'challenge_resolved':
      return `${loc} ChallengeResolved upheld=${entry.args.challengeUpheld} resolver=${entry.args.resolver}`;
    case 'proposal_expired':
      return `${loc} ProposalExpired reason=${EXPIRY_REASON_LABELS[entry.args.reason] ?? entry.args.reason}`;
    case 'state_transitioned':
      return `${loc} StateTransitioned ${stateOf(entry.args.previousState)} -> ${stateOf(entry.args.newState)} version=${entry.args.version.toString()} (${entry.args.agreeing}/${entry.args.participants} agreeing)`;
  }
}

async function main(): Promise<void> {
  console.log('=== ARK Protocol SDK Demo: API Health (LOCAL ANVIL ONLY, SIMULATED MONITORS) ===');
  console.log('Note: Monitor reports are simulated locally using Anvil default dev keys.\n');

  const externalRpc = process.env.ARK_RPC_URL?.trim();
  let anvil: ChildProcess | null = null;
  let rpcUrl = externalRpc ?? '';
  const managedAnvil = !externalRpc;

  try {
    if (managedAnvil) {
      const port = await findFreePort();
      rpcUrl = `http://127.0.0.1:${port}`;
      console.log(`Starting ephemeral local Anvil on ${rpcUrl}...`);
      anvil = spawn(
        'anvil',
        ['--host', '127.0.0.1', '--port', String(port), '--chain-id', '31337', '--silent'],
        { cwd: repoRoot, stdio: ['ignore', 'pipe', 'pipe'] },
      );
      await waitForAnvil(rpcUrl);
      console.log('Running script/deploy-local.sh to deploy contracts and register demo...');
      await runDeployLocal(rpcUrl);
    }

    const publicClient = createPublicClient({
      chain: foundry,
      transport: http(rpcUrl),
    });

    const chainId = await publicClient.getChainId();
    if (chainId !== 31337) {
      throw new Error(
        `Refusing to run against chain ${chainId}; this demo is for local Anvil (31337) only.`,
      );
    }

    const manifestPath = resolve(repoRoot, 'deployments/31337.json');
    if (!existsSync(manifestPath)) {
      throw new Error(`Missing ${manifestPath}; run script/deploy-local.sh first.`);
    }

    const loaded = loadManifest(readFileSync(manifestPath, 'utf8'));
    if (!loaded.demo) {
      throw new Error('Manifest does not contain a demo section.');
    }

    const demo = loaded.demo;
    const OFFLINE = demo.states.OFFLINE!;
    const HEALTHY = demo.states.HEALTHY!;

    const stateLabels = new Map<Hex, string>(
      Object.entries(demo.states).map(([name, id]) => [id, name]),
    );
    const sourceLabels = new Map<Hex, string>(
      Object.entries(demo.sources).map(([name, src]) => [src.sourceId, name]),
    );

    const relayerAccount = privateKeyToAccount(ANVIL_DEV_RELAYER_KEY);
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

    const policy = await ark.getPolicy(demo.policyId);
    const initialState = await ark.getState(demo.subjectId);
    console.log(`\nSubject: ${demo.subjectId}`);
    console.log(
      `Initial state: ${stateLabels.get(initialState.currentState) ?? initialState.currentState} (version ${initialState.version.toString()})`,
    );
    console.log(
      `Policy: minParticipants=${policy.minParticipants}, minAgreeing=${policy.minAgreeing}, minAgreementBps=${policy.minAgreementBps}, challengePeriod=${policy.challengePeriod}s, evidenceTTL=${policy.evidenceTTL}s`,
    );

    // Ensure observation timestamp is strictly after every source's activeSince.
    const sources = await ark.getSubjectSources(demo.subjectId);
    const maxActiveSince = sources.reduce(
      (max, src) => (src.activeSince > max ? src.activeSince : max),
      0n,
    );
    const latestBlock = await publicClient.getBlock({ blockTag: 'latest' });
    if (latestBlock.timestamp <= maxActiveSince) {
      await rpcCall(rpcUrl, 'evm_increaseTime', [Number(maxActiveSince + 1n - latestBlock.timestamp)]);
    }
    await rpcCall(rpcUrl, 'evm_mine');

    const observedAt = (await publicClient.getBlock({ blockTag: 'latest' })).timestamp;
    const validUntil = observedAt + BigInt(policy.evidenceTTL);

    // 1. Three simulated monitors sign off-chain and relayer submits on-chain.
    console.log('\n1. Signing and submitting 3 SIMULATED monitor reports (2 OFFLINE, 1 HEALTHY)...');
    const reports = [
      { name: 'monitor-1' as const, outcomeName: 'OFFLINE', outcome: OFFLINE },
      { name: 'monitor-2' as const, outcomeName: 'OFFLINE', outcome: OFFLINE },
      { name: 'monitor-3' as const, outcomeName: 'HEALTHY', outcome: HEALTHY },
    ];

    for (const report of reports) {
      const account = privateKeyToAccount(ANVIL_DEV_MONITOR_KEYS[report.name]);
      const sourceId = demo.sources[report.name]!.sourceId;
      const evidenceHash = keccak256(
        encodeAbiParameters(
          [{ type: 'string' }, { type: 'bytes32' }, { type: 'bytes32' }, { type: 'uint64' }],
          ['ark-demo SIMULATED probe report', sourceId, report.outcome, observedAt],
        ),
      );

      const typedData = await ark.buildEvidenceTypedData({
        subjectId: demo.subjectId,
        sourceId,
        evidenceHash,
        outcome: report.outcome,
        observedAt,
        validUntil,
        nonce: observedAt,
      });

      const signed = await signEvidence(account, typedData);
      const localId = computeEvidenceId({ typedData, signer: account.address });

      const tx = await ark.submitEvidence(signed);
      const { events } = await tx.wait();
      const submitted = events.find((e) => e.eventName === 'EvidenceSubmitted');
      if (!submitted || submitted.eventName !== 'EvidenceSubmitted') {
        throw new Error(`Expected EvidenceSubmitted event for ${report.name}`);
      }
      if (submitted.args.evidenceId !== localId) {
        throw new Error(`EvidenceId mismatch for ${report.name}`);
      }

      console.log(
        `   [SIMULATED] ${report.name} -> ${report.outcomeName} | evidenceId=${localId} | tx=${tx.hash}`,
      );
    }

    // 2. Propose OFFLINE (passes: 2/3 agreeing = 6666 bps >= 6000 bps).
    console.log('\n2. Proposing transition to OFFLINE...');
    const proposeTx = await ark.proposeTransition({
      subjectId: demo.subjectId,
      toState: OFFLINE,
    });
    const proposeResult = await proposeTx.wait();
    const proposedEvent = proposeResult.events.find((e) => e.eventName === 'TransitionProposed');
    if (!proposedEvent || proposedEvent.eventName !== 'TransitionProposed') {
      throw new Error('Expected TransitionProposed event');
    }
    const proposalId = proposedEvent.args.proposalId;
    const proposal = await ark.getProposal(proposalId);
    console.log(
      `   Proposed OFFLINE | proposalId=${proposalId} | status=${PROPOSAL_STATUS_LABELS[proposal.status]} | agreeing=${proposal.agreeing}/${proposal.participants} | challengeDeadline=${proposal.challengeDeadline.toString()}`,
    );

    // 3. Propose HEALTHY on the same evidence — must fail with InsufficientQuorum(1, 2).
    console.log('\n3. Attempting to propose HEALTHY on the same evidence (expected failure)...');
    let failedAsExpected = false;
    try {
      await ark.proposeTransition({ subjectId: demo.subjectId, toState: HEALTHY });
    } catch (err) {
      const decoded = decodeArkError(err);
      if (!isArkErrorName(decoded, 'InsufficientQuorum')) {
        throw new Error(`Expected InsufficientQuorum, got: ${decoded?.name ?? String(err)}`);
      }
      failedAsExpected = true;
      console.log(
        `   Decoded revert: ${decoded.name}(agreeing=${decoded.args.agreeing.toString()}, required=${decoded.args.required.toString()}) — ${decoded.message}`,
      );
    }
    if (!failedAsExpected) {
      throw new Error('Proposing HEALTHY unexpectedly succeeded');
    }

    // 4. Advance Anvil time past challengeDeadline.
    console.log('\n4. Advancing local Anvil time past challengeDeadline...');
    const nowBlock = await publicClient.getBlock({ blockTag: 'latest' });
    const delta = Number(proposal.challengeDeadline - nowBlock.timestamp);
    if (delta > 0) {
      await rpcCall(rpcUrl, 'evm_increaseTime', [delta]);
    }
    await rpcCall(rpcUrl, 'evm_mine');
    const afterWarp = (await publicClient.getBlock({ blockTag: 'latest' })).timestamp;
    console.log(
      `   Chain timestamp=${afterWarp.toString()} (challengeDeadline=${proposal.challengeDeadline.toString()})`,
    );

    // 5. Finalize proposal.
    console.log('\n5. Finalizing OFFLINE transition...');
    const finalizeTx = await ark.finalize(proposalId);
    await finalizeTx.wait();
    const finalState = await ark.getState(demo.subjectId);
    console.log(
      `   Finalized! currentState=${stateLabels.get(finalState.currentState) ?? finalState.currentState} version=${finalState.version.toString()} lastTransitionAt=${finalState.lastTransitionAt.toString()}`,
    );

    // 6. Rebuild and print full timeline from logs only.
    console.log('\n6. Rebuilt subject timeline (from logs only):');
    const timeline = await ark.getTimeline({ subjectId: demo.subjectId, fromBlock: 0n });
    for (const entry of timeline) {
      console.log(`   ${formatTimelineEntry(entry, stateLabels, sourceLabels)}`);
    }
  } finally {
    if (managedAnvil) {
      await stopProcess(anvil);
      cleanupManagedArtefacts();
    }
  }
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
