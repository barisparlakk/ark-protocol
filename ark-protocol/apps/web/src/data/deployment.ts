export const DEPLOYMENT = {
  chainId: 10143,
  network: 'Monad Testnet',
  explorer: 'https://testnet.monadvision.com',
  contracts: [
    { name: 'ArkHub', address: '0xa852f00304C995Fe2C9a18Ce872FeAD8b9D1E9eB' },
    { name: 'ArkRegistry', address: '0x44a270143B64936A5cd14624E0F3aE03cFc2d341' },
    { name: 'ArkEvidence', address: '0xD2e8cc58ea45AF00966f814E8c8357695B246c7d' },
    { name: 'ArkStateEngine', address: '0x003fE8c8Ae2db8b51ABa00C392B6D120a9616bdC' },
  ],
} as const;
