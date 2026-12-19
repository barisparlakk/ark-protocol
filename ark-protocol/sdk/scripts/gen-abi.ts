import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const sdkRoot = resolve(scriptDir, '..');
const abiDir = resolve(sdkRoot, '../abi');
const outDir = resolve(sdkRoot, 'src/abi');

const HEADER = [
  '// Generated from abi/*.json — do not edit by hand.',
  '// Run `pnpm --filter @ark-protocol/sdk gen:abi` to regenerate.',
  '',
].join('\n');

function toConstName(contractName: string): string {
  const camel = contractName.charAt(0).toLowerCase() + contractName.slice(1);
  return `${camel}Abi`;
}

function main(): void {
  const jsonFiles = readdirSync(abiDir)
    .filter((file) => file.endsWith('.json'))
    .sort((a, b) => a.localeCompare(b));

  if (jsonFiles.length === 0) {
    throw new Error(`No ABI JSON files found in ${abiDir}`);
  }

  mkdirSync(outDir, { recursive: true });

  const exports: Array<{ contractName: string; constName: string }> = [];

  for (const file of jsonFiles) {
    const contractName = file.replace(/\.json$/, '');
    const constName = toConstName(contractName);
    const raw = readFileSync(join(abiDir, file), 'utf8');
    const parsed: unknown = JSON.parse(raw);

    if (!Array.isArray(parsed)) {
      throw new Error(`Expected ABI JSON array in ${file}`);
    }

    const formatted = JSON.stringify(parsed, null, 2);
    const tsSource = `${HEADER}export const ${constName} = ${formatted} as const;\n`;
    writeFileSync(join(outDir, `${contractName}.ts`), tsSource, 'utf8');
    exports.push({ contractName, constName });
  }

  const indexLines = [
    HEADER.trimEnd(),
    '',
    ...exports.map(
      ({ contractName, constName }) =>
        `export { ${constName} } from './${contractName}.js';`,
    ),
    '',
    ...exports.map(
      ({ contractName, constName }) =>
        `import { ${constName} } from './${contractName}.js';`,
    ),
    '',
    'export const arkAbis = {',
    ...exports.map(({ contractName, constName }) => `  ${contractName}: ${constName},`),
    '} as const;',
    '',
    'export type ArkContractName = keyof typeof arkAbis;',
    '',
  ];

  writeFileSync(join(outDir, 'index.ts'), indexLines.join('\n'), 'utf8');
  console.log(
    `Generated ${exports.length} ABI modules in ${outDir}: ${exports.map((e) => e.contractName).join(', ')}`,
  );
}

main();
