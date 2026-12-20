// Regenerates electron-builder's .exe.blockmap after external code signing alters installer bytes.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join, resolve } from 'node:path';
import { gunzipSync } from 'node:zlib';

const require = createRequire(import.meta.url);
const { buildBlockMap } = require('app-builder-lib/out/targets/blockmap/blockmap');

const targetDir = resolve(process.argv[2] ?? 'release');
const exes = readdirSync(targetDir).filter((name) => name.toLowerCase().endsWith('.exe'));

if (exes.length !== 1) {
  throw new Error(`Expected exactly 1 .exe in ${targetDir}, found ${exes.length}: ${exes.join(', ') || '(none)'}`);
}

const exeName = exes[0];
const exePath = join(targetDir, exeName);
const blockmapPath = `${exePath}.blockmap`;

await buildBlockMap(exePath, 'gzip', blockmapPath);

const exeSize = statSync(exePath).size;
const blockmap = JSON.parse(gunzipSync(readFileSync(blockmapPath)).toString('utf8'));
const fileEntry = blockmap?.files?.[0];

if (!fileEntry || !Array.isArray(fileEntry.sizes)) {
  throw new Error(`Unexpected blockmap structure in ${blockmapPath}`);
}

const summedSize = fileEntry.sizes.reduce((total, size) => total + size, 0);
if (summedSize !== exeSize) {
  throw new Error(`Blockmap size mismatch for ${exeName}: blockmap sums to ${summedSize} bytes, exe is ${exeSize} bytes`);
}

console.log(`Regenerated blockmap for ${exeName} (${exeSize} bytes, ${fileEntry.sizes.length} blocks)`);
