import {build} from 'esbuild';
import {copyFile, mkdir} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';

const out = new URL('../../web/legacy-web/', import.meta.url);
await mkdir(out, {recursive:true});
await copyFile(new URL(import.meta.resolve('@jitl/quickjs-wasmfile-release-sync/wasm')),new URL('quickjs.wasm',out));
await copyFile(new URL('./node_modules/@jitl/quickjs-wasmfile-release-sync/LICENSE',import.meta.url),new URL('LICENSE.txt',out));
await build({
  entryPoints:['sandbox.mjs'], platform:'browser', format:'esm',
  bundle:true, minify:true, target:'es2022', legalComments:'eof',
  outfile:fileURLToPath(new URL('sandbox.js',out)),
});
