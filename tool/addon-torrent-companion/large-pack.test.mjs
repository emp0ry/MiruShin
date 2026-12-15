import { strict as assert } from 'node:assert';
import { createHash, randomBytes } from 'node:crypto';
import dns from 'node:dns/promises';
import { once } from 'node:events';
import { syncBuiltinESMExports } from 'node:module';
import { createServer } from 'node:net';
import { test } from 'node:test';
import bencode from 'bencode';
import Wire from 'bittorrent-protocol';
import utMetadata from 'ut_metadata';
import { startCompanion } from './companion.mjs';

const MiB = 1024 ** 2;
const piece = 4 * MiB;
const data = Buffer.alloc(piece, 42);
data.write('ftypisom', 4);
const sha1 = bytes => createHash('sha1').update(bytes).digest();

// Two loopback peers exchange real BEP 9 metadata and SHA-1 checked pieces.
// The large file lengths exist only in the index, no large assets are needed.
test('managed playback selects an episode beyond 40 GiB and seeks past 20 GiB', {
  timeout: 30_000,
}, async t => {
  const files = [
    { path: ['Disc 1', 'Movie.mkv'], length: 48 * 1024 * MiB },
    { path: ['Disc 2', 'Episode.mp4'], length: 3 * MiB },
    { path: ['Disc 3', 'Movie.mkv'], length: 26 * 1024 * MiB },
  ];
  const length = files.reduce((n, f) => n + f.length, 0);
  const count = Math.ceil(length / piece);
  const pieces = Buffer.alloc(count * 20, sha1(data));
  sha1(data.subarray(0, length % piece)).copy(pieces, (count - 1) * 20);
  const info = bencode.encode({ files, name: 'Fixture', 'piece length': piece, pieces });
  const hash = sha1(info).toString('hex');
  const served = new Set();
  const sockets = new Set();
  const peers = [0, 1].map(() => createServer(socket => {
    sockets.add(socket);
    socket.on('error', () => {});
    socket.on('close', () => sockets.delete(socket));
    const wire = new Wire('tcpIncoming', 1);
    wire.once('crypto-infohash', () => wire.setInfoHash(hash));
    wire.on('error', () => {});
    wire.use(utMetadata(info));
    wire.on('handshake', () => {
      wire.handshake(hash, randomBytes(20));
      wire.bitfield(Buffer.alloc(Math.ceil(count / 8), 255));
      wire.unchoke();
    });
    wire.on('request', (index, offset, size, respond) => {
      served.add(index);
      respond(null, data.subarray(offset, offset + size));
    });
    socket.pipe(wire).pipe(socket);
  }));
  for (const server of peers) {
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
  }
  t.after(() => {
    for (const socket of sockets) socket.destroy();
    for (const server of peers) server.close();
    t.mock.restoreAll();
    syncBuiltinESMExports();
  });
  // The managed loader selects TCP-only dependencies. Disable discovery
  // in this test process and allow only the two test sockets above.
  const engine = await startCompanion({ managed: true });
  t.after(() => engine.close());
  t.mock.method(dns, 'lookup', async () => [{ address: '8.8.8.8', family: 4 }]);
  syncBuiltinESMExports();
  const WebTorrent = (await import('webtorrent')).default;
  let active;
  const add = WebTorrent.prototype.add;
  t.mock.method(WebTorrent.prototype, 'add', function (id, opts) {
    assert.equal(id, hash);
    this.tracker = false;
    this.blocked = { contains: host => host !== '127.0.0.1' };
    const torrent = add.call(this, id, { ...opts, announce: [] });
    active = torrent;
    torrent.once('infoHash', () => {
      for (const peer of peers) torrent.addPeer('127.0.0.1:' + peer.address().port);
    });
    return torrent;
  });
  async function read(file, start, size) {
    const result = await fetch(engine.base + hash + '/' + file + '.media', {
      headers: { Range: 'bytes=' + start + '-' + (start + size - 1) },
      signal: AbortSignal.timeout(15_000),
    });
    assert.equal(result.status, 206, 'range returned HTTP ' + result.status);
    assert.equal(result.headers.get('content-range'),
      'bytes ' + start + '-' + (start + size - 1) + '/' + files[file].length);
    return Buffer.from(await result.arrayBuffer());
  }
  assert.deepEqual(await read(1, 0, 4096), data.subarray(0, 4096));
  assert.deepEqual([...served], [files[0].length / piece]);
  const position = 22 * 1024 * MiB + MiB - 1024;
  assert.deepEqual(await read(2, position, 4096),
    Buffer.concat([data.subarray(-1024), data.subarray(0, 3072)]));
  assert.equal(served.size, 3);
  assert.deepEqual(await read(0, 0, 1), data.subarray(0, 1));
  assert.equal(served.size, 4);

  // A movie read must not retain the entire file. Check exact ranges after
  // eviction, including overlapping reader cancellation and a seek back.
  const first = files[0].length / piece;
  const movie = await fetch(engine.base + hash + '/0.media', {
    headers: { Range: 'bytes=0-' + (26 * piece - 1) },
    signal: AbortSignal.timeout(15_000),
  });
  assert.equal(movie.status, 206);
  let bytes = 0;
  for await (const chunk of movie.body) bytes += chunk.length;
  assert.equal(bytes, 26 * piece);
  assert.equal(active.bitfield.get(first), false);
  assert.ok(active.store.store.bytes <= 96 * MiB);
  served.clear();
  const reads = await Promise.all([read(1, 0, 4096), read(1, 128, 2048)]);
  assert.deepEqual(reads[0], data.subarray(0, 4096));
  assert.deepEqual(reads[1], data.subarray(128, 2176));
  assert.deepEqual([...served], [first]);
  assert.equal(active.bitfield.get(first), true);

  const open = await fetch(engine.base + hash + '/0.media', {
    headers: { Range: 'bytes=' + (128 * piece) + '-' },
    signal: AbortSignal.timeout(10_000),
  });
  await open.body.cancel();
  for (let i = 0; i < 50 && active._selections.length; i++) {
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  assert.equal(active._selections.length, 0);
  assert.equal(active.listenerCount('verified'), 0);
  assert.ok(served.size < 12);
});
