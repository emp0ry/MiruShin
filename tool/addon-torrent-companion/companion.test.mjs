import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { get } from 'node:http';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { startCompanion, idleCandidate, selectVideo, videoType, rangeProgress, RangeGuard } from './companion.mjs';

test('abandoning metadata releases slots without disrupting a second reader', async () => {
  // Offline, no trackers. Every live request should remain pending until
  // metadata timeout. Early 503 means a leaked slot or premature teardown.
  // Load the same TCP-only WebTorrent module used by the packaged runtime.
  const bootstrap = await startCompanion({ managed: true });
  await bootstrap.close();
  const engine = await startCompanion();
  const pending = new Set();
  const responses = [];
  function request(id) {
    const req = get(engine.base + id.repeat(40) + '/largest.mp4', (res) => {
      responses.push([id, res.statusCode, res.headers['x-mirushin-failure']]);
      res.resume();
    });
    req.on('error', () => {});
    pending.add(req);
    return req;
  }
  try {
    const status = engine.base + 'a'.repeat(40) + '/largest.mp4/status';
    assert.equal((await fetch(status)).status, 404);
    request('a');
    await delay(120);
    assert.deepEqual(await (await fetch(status)).json(), {
      peers: 0, bytesPerSecond: 0, metadata: false, ready: false,
    });
    assert.equal((await fetch(status, { headers: { Origin: 'https://example.org' } })).status, 404);
    for (const id of ['a','b','c','d','e','f','1','2']) {
      const req = request(id);
      await once(req, 'finish');
      await delay(70);
      req.destroy();
      await delay(50);
    }
    assert.deepEqual(responses, []);
    for (let i = 0; i < 130 && !responses.length; i++) await delay(100);
    assert.deepEqual(responses, [['a', 503, 'no-peers']]);
    request('a');
    await delay(120);
    assert.equal(responses.length, 1);
  } finally {
    for (const req of pending) req.destroy();
    await engine.close();
  }
});

test('managed discovery pins only public IPv4 even if one lookup fails', async () => {
  const { bundledTrackers } = await import('./companion.mjs');
  const client = { blocked: { contains: ip => ip.startsWith('127.') } };
  const result = await bundledTrackers(client, async (host, options) => {
    assert.equal(options.family, 4);
    if (host === 'tracker.opentrackr.org') throw new Error('unreachable');
    return ['127.0.0.1', '::1', '8.8.8.8'].map(address => ({address}));
  });
  assert.deepEqual(result, ['udp://8.8.8.8:80/announce']);
  assert.deepEqual(await bundledTrackers(client, async () => [{address:'127.0.0.1'}]), []);
});

test('idle slots are reusable without displacing a reader or a probe handoff', () => {
  const slots = new Map([
    ['opening', {pending: true, lastUsed: 1}],
    ['reading', {readers: 1, lastUsed: 2}],
    ['handoff', {lastUsed: 9999}],
  ]);
  assert.equal(idleCandidate(slots, 10000), undefined);
  slots.set('second', {lastUsed: 4900});
  slots.set('first', {lastUsed: 3000});
  assert.equal(idleCandidate(slots, 10000)[0], 'first');
});

test('managed files have independent indices, old mp4 route stays narrow', () => {
  const files = ['clip.mp4','doc.WEBM','film.MKV','cover.jpg','film.mkv.exe']
    .map((name, length) => ({ name, length: length + 1 }));
  assert.equal(selectVideo(files, 'largest', 'media'), files[2]);
  assert.equal(selectVideo(files, 'largest', 'mp4'), files[0]);
  assert.equal(videoType(selectVideo(files, '1', 'media')), 'video/webm');
  assert.equal(videoType(files[2]), 'video/x-matroska');
  assert.equal(selectVideo(files, '2', 'mp4'), null);
  assert.equal(selectVideo(files, '4', 'media'), null);
  assert.equal(selectVideo(files, '99', 'media'), null);
});

test('the selected file offset and both boundary pieces count, unrelated traffic does not', () => {
  const torrent = {
    pieceLength: 16384, length: 36864,
    pieces: [{ missing: 0 }, { missing: 8192 }, { missing: 1024 }],
    bitfield: { get: i => i === 0 },
  };
  const file = { offset: 32768 - 1000, length: 5096 };
  assert.deepEqual(rangeProgress(torrent, file, 0, 4095), { rangeBytes: 11264, rangeSize: 20480 });
  torrent.pieces[0].missing = 16384;
  assert.deepEqual(rangeProgress(torrent, file, 0, 4095), { rangeBytes: 11264, rangeSize: 20480 });
  torrent.bitfield.get = i => i === 1;
  torrent.pieces[1] = null;
  assert.equal(rangeProgress(torrent, file, 0, 4095).rangeBytes, 19456);
  assert.deepEqual(rangeProgress(torrent, file, 4096, 5095), { rangeBytes: 3072, rangeSize: 4096 });
  assert.deepEqual(rangeProgress(torrent, undefined, 0, 4095), {});
  assert.deepEqual(rangeProgress(torrent, file, 9999, 9999), {});
});

test('piece watchdog renews on useful progress, bounds stalls and resets on delivery', () => {
  const wait = new RangeGuard(0);
  assert.equal(wait.expired(23000, 116992 * 23), false);
  assert.equal(wait.expired(33000, 116992 * 33), false);
  assert.equal(wait.expired(45000, 0), false);
  assert.equal(wait.expired(58000, 116992 * 33), true);
  wait.delivered(59000);
  assert.equal(wait.expired(60000, 1), false);
  for (let i = 1; i < 12; i++) assert.equal(wait.expired(59000 + 10000 * i, i + 1), false);
  assert.equal(wait.expired(179000, 99), true);
  assert.equal(new RangeGuard(0).expired(25000, undefined), true);
});
