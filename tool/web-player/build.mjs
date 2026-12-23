import {build} from 'esbuild';
import {copyFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';

const out = new URL('../../web/player-libs/', import.meta.url);
await mkdir(out, {recursive:true});
const hls = new URL('./node_modules/hls.js/', import.meta.url);
await copyFile(new URL('dist/hls.min.js', hls), new URL('hls.js', out));
await build({
  entryPoints: ['mp4.mjs'], platform: 'browser', format: 'iife',
  globalName: 'MiruMp4', bundle: true, minify: true, target: 'es2022',
  legalComments: 'eof', outfile: fileURLToPath(new URL('mp4.js', out)),
});
const licenses = await Promise.all(['hls.js','mp4box'].map(async name =>
  name + '\n' + await readFile(new URL('./node_modules/' + name + '/LICENSE', import.meta.url), 'utf8')
));
await writeFile(new URL('LICENSE.txt', out), licenses.join('\n\n'));
