import { build } from 'esbuild';
import { copyFile, mkdir, readFile, readdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('.', import.meta.url));
const dist = new URL('./dist/', import.meta.url);

await mkdir(dist, { recursive: true });
const { metafile } = await build({
  absWorkingDir: root,
  entryPoints: ['src/main.jsx'],
  outfile: 'dist/yura.js',
  bundle: true,
  minify: true,
  legalComments: 'eof',
  jsx: 'automatic',
  target: 'safari17',
  format: 'iife',
  metafile: true,
  define: { 'process.env.NODE_ENV': '"production"' },
});

const packages = new Set();
for (const input of Object.keys(metafile.inputs)) {
  const match = input.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//);
  if (match) packages.add(match[1]);
}
const licenses = await Promise.all([...packages].sort().map(async (packagePath) => {
  const folder = join(root, packagePath);
  const files = (await readdir(folder)).filter((file) => /^licen[cs]e(?:$|[._-])/i.test(file)).sort();
  if (!files.length) return '';
  const texts = await Promise.all(files.map((file) => readFile(join(folder, file), 'utf8')));
  return `===== ${packagePath.slice(packagePath.lastIndexOf('node_modules/') + 'node_modules/'.length)} =====\n${texts.join('\n').trim()}`;
}));
await Promise.all([
  copyFile(new URL('./index.html', import.meta.url), new URL('index.html', dist)),
  copyFile(new URL('./LICENSE.OpenDots', import.meta.url), new URL('LICENSE.OpenDots', dist)),
  writeFile(new URL('THIRD-PARTY-LICENSES.txt', dist), licenses.filter(Boolean).join('\n\n') + '\n'),
]);
