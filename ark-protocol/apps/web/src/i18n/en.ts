import type { Strings } from './tr';

export const EN: Strings = {
  title: 'ARK, evidence becomes state',
  nav: {
    ariaLabel: 'Main menu',
    brand: 'ARK',
    links: [
      { href: '#nasil', label: 'How it works' },
      { href: '#kanit', label: 'Evidence' },
      { href: '#gelistirici', label: 'Developers' },
    ],
    cta: {
      href: '#demo',
      label: 'Open demo',
    },
  },
  watchers: {
    prefix: 'Monitor ',
    codes: ['A', 'B', 'C'],
    waiting: 'waiting',
  },
  outcomes: {
    ok: 'Healthy',
    off: 'Offline',
  },
  state: {
    subject: 'production-api',
    initialVersion: 4,
    meta(version: number, txShort?: string): string {
      return `production-api, version ${version}` + (txShort ? `, tx ${txShort}` : '');
    },
    phaseProposal(outcomeLabel: string, seconds: number): string {
      return `Proposal: ${outcomeLabel}, ${seconds} s to challenge`;
    },
    phaseFinalized: 'Finalized on-chain',
    phaseQuorum(matched: number, required: number): string {
      return `Quorum ${matched} / ${required}`;
    },
  },
  hero: {
    headingLine1: 'Evidence becomes',
    headingLine2: 'state on-chain.',
    body: 'Signed reports from independent monitors are weighed by the policy quorum. When the challenge window closes, the result is final on-chain.',
    primaryAction: 'Run the live demo',
    secondaryAction: {
      href: '#nasil',
      label: 'How it works',
    },
    simulationNote:
      'Monitor reports are simulated. Signature checks, proposal and finalization are real transactions. Timings are accelerated.',
  },
  story: {
    stepLabel(step: number, total: number): string {
      return `Step ${step} / ${total}`;
    },
    step2: {
      title: 'Every monitor signs what it sees.',
      body: 'Three independent monitors measure the same service. Each report is signed with EIP-712: who saw what, and when, is verified on-chain.',
      rows: [
        { label: 'subjectId', value: 'production-api', labelMono: true, valueMono: false },
        { label: 'outcome', value: 'OFFLINE', labelMono: true, valueMono: false },
        { label: 'observedAt', value: '14:02:11', labelMono: true, valueMono: false },
        { label: 'validUntil', value: '14:07:11', labelMono: true, valueMono: false },
        { label: 'nonce', value: '41', labelMono: true, valueMono: false },
        { label: 'signature', value: '0x9f3c…a71e', labelMono: false, valueMono: true },
      ],
      note: 'Sample data. Real signatures appear in the demo.',
    },
    step3: {
      title: 'The policy weighs the majority, not one report.',
      body: 'The latest evidence of every active source counts, dissent included. A proposer cannot leave out the reports it dislikes.',
      rows: [
        { label: 'Min participants', value: '2' },
        { label: 'Min agreeing', value: '2' },
        { label: 'Agreement ratio', value: '60%' },
        { label: 'This round', value: '3 reports, 2 Offline, 1 Healthy' },
      ],
      note: 'Values of the demo policy.',
    },
    step4: {
      title: 'The result is not written at once; it is open to challenge.',
      body: 'A proposal opens a challenge window. The subject owner or an active source can challenge; a separate resolver decides. The resolver is time-bound too, so a subject never freezes.',
      remaining(seconds: number): string {
        return `Time left to challenge: ${seconds} s`;
      },
      progressAriaLabel: 'Challenge window progress',
    },
    step5: {
      title: 'When the window closes, the state is final on-chain.',
      body: 'The finalized state is written on-chain with a version number. Other contracts and apps read it with a single call.',
      statusLabel: 'State',
      statusValue: 'OFFLINE',
      versionLabel: 'Version',
      versionValue: '4 → 5',
      txLabel: 'Transaction',
      note: 'Sample transaction. The real hash appears in the demo.',
    },
  },
  testnet: {
    eyebrow: 'Monad Testnet · chain 10143',
    title: 'The contracts are live on-chain.',
    body: "ARK's four contracts are deployed on Monad Testnet. Every address opens in the explorer; evidence, proposal and finalization events are read from these addresses.",
    openExplorer: 'Open in explorer ↗',
    copy: 'Copy',
    copied: 'Copied',
  },
};
