import { performance } from 'node:perf_hooks';
import { isIPv4 } from 'node:net';
import { randomBytes } from 'node:crypto';
import { lookup } from 'node:dns/promises';
import { once } from 'node:events';
import { Readable } from 'node:stream';
import { realpathSync } from 'node:fs';
import { createServer } from 'node:http';
import { registerHooks } from 'node:module';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const HOST = '127.0.0.1';
const LIMIT = 4;
const IDLE = 120_000;
const PRIVATE_PEERS = [
  '0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8',
  '169.254.0.0/16', '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24',
  '192.88.99.0/24', '192.168.0.0/16', '198.18.0.0/15', '198.51.100.0/24',
  '203.0.113.0/24', '224.0.0.0/3',
];
const TRACKERS = [['tracker.opentrackr.org', 1337], ['open.stealth.si', 80]];

// Never evict an active range, discovery, or the brief handoff between
// checking a header and attaching a decoder. Only reuse truly idle slots.
export function idleCandidate(entries, now) {
  let victim;
  for (const [key, entry] of entries) {
    if (entry.readers || entry.pending || now - entry.lastUsed < 5000) continue;
    if (!victim || entry.lastUsed < victim[1].lastUsed) victim = [key, entry];
  }
  return victim;
}

const MiB = 1024 ** 2;
const CACHE_BYTES = 96 * MiB;
const MAX_READERS = 8;

// The managed client always starts empty. WebTorrent verifies a piece before
// calling put. Do not create all files or let a long movie fill the disk.
class PlaybackStore {
  constructor(chunkLength, { torrent, length }) {
    this.chunkLength = chunkLength;
    this.torrent = torrent;
    this.length = length;
    this.chunks = new Map();
    this.bytes = 0;
  }

  get(index, options, callback) {
    if (typeof options === 'function') return this.get(index, null, options);
    const chunk = this.chunks.get(index);
    if (!chunk) return queueMicrotask(() => callback(missingPiece));
    const start = options?.offset ?? 0;
    const end = start + (options?.length ?? chunk.length - start);
    if (start < 0 || end < start || end > chunk.length) {
      return queueMicrotask(() => callback(missingPiece));
    }
    this.chunks.delete(index);
    this.chunks.set(index, chunk);
    queueMicrotask(() => callback(null, chunk.subarray(start, end)));
  }

  put(index, chunk, callback) {
    const expected = Math.min(this.chunkLength, this.length - index * this.chunkLength);
    if (!this.torrent || !Number.isSafeInteger(index) || index < 0 ||
        !expected || chunk.length !== expected || expected > CACHE_BYTES) {
      return queueMicrotask(() => callback(missingPiece));
    }
    this.bytes -= this.chunks.get(index)?.length ?? 0;
    this.chunks.delete(index);
    while (this.bytes + expected > CACHE_BYTES) {
      const oldest = this.chunks.keys().next().value;
      this.bytes -= this.chunks.get(oldest).length;
      this.chunks.delete(oldest);
      // WebTorrent 3.0.21 resets the bitfield, piece buffer and file.done.
      // deselect:true prevents an evicted piece being fetched until needed.
      this.torrent._markUnverified(oldest);
    }
    this.chunks.set(index, chunk);
    this.bytes += expected;
    queueMicrotask(callback);
  }

  close(callback) {
    this.chunks.clear();
    this.bytes = 0;
    this.torrent = null;
    queueMicrotask(callback);
  }

  destroy(callback) { this.close(callback); }
}

const missingPiece = new Error('Piece not cached');

// WebTorrent's ordinary file iterator selects the entire open-ended HTTP
// range. Keep one short window per decoder request and release it on seek.
// Stream selections are reference-counted separately for overlapping reads.
async function* playbackRange(torrent, file, start, end, signal) {
  const size = torrent.pieceLength;
  const ahead = Math.max(1, Math.floor(8 * MiB / size));
  const last = Math.floor((file.offset + end) / size);
  let cursor = file.offset + start;
  const stop = file.offset + end + 1;
  while (cursor < stop) {
    signal.throwIfAborted();
    const first = Math.floor(cursor / size);
    const through = Math.min(last, first + ahead - 1);
    torrent._select(first, through, 1, null, true);
    try {
      for (let i = first; i <= through; i++) {
        signal.throwIfAborted();
        if (!torrent.bitfield.get(i)) {
          // A concurrent seek may have evicted a prefetched piece after
          // WebTorrent advanced the window. Restore demand for that piece.
          if (i !== first) torrent._select(i, i, 2, null, true);
          try {
            torrent.critical(i, i);
            while (!torrent.bitfield.get(i)) await once(torrent, 'verified', { signal });
          } finally {
            if (i !== first && !torrent.destroyed) torrent._deselect(i, i, true);
          }
        }
        const offset = cursor - i * size;
        const length = Math.min(size - offset, stop - cursor);
        const bytes = await new Promise((resolve, reject) => {
          torrent.store.get(i, { offset, length }, (error, buf) =>
            error ? reject(error) : resolve(buf));
        });
        if (bytes.length !== length) throw missingPiece;
        cursor += length;
        yield bytes;
      }
    } finally {
      if (!torrent.destroyed) torrent._deselect(first, through, true);
    }
  }
}

function playbackError(reason) {
  return Object.assign(new Error('Playback unavailable'), { reason });
}

async function loadWebTorrent(managed) {
  // The bundled engine uses TCP peers and UDP trackers. Select the polyfill's
  // existing browser entry, which exposes no WebRTC globals in Node.
  const useWorkerGlobal = managed && !('self' in globalThis);
  if (useWorkerGlobal) globalThis.self = globalThis;
  const hooks = managed ? registerHooks({
    resolve(specifier, context, nextResolve) {
      if (specifier !== 'webrtc-polyfill') return nextResolve(specifier, context);
      const conditions = [...context.conditions.filter((value) => value !== 'node'), 'browser'];
      return nextResolve(specifier, { ...context, conditions });
    },
  }) : null;
  try {
    return (await import('webtorrent')).default;
  } finally {
    hooks?.deregister();
    if (useWorkerGlobal) delete globalThis.self;
  }
}

// Only the built-in UDP trackers may announce. Pin a checked public
// address for each host and bound lookup independently of metadata.
export async function bundledTrackers(client, resolve = lookup) {
  const results = await Promise.allSettled(TRACKERS.map(async ([host, port]) => {
    let timer;
    try {
      const addresses = await Promise.race([
        resolve(host, { all: true, family: 4 }),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error('Tracker lookup timed out')), 2500);
        }),
      ]);
      const selected = addresses.find(({ address }) =>
        isIPv4(address) && !client.blocked.contains(address));
      return selected ? 'udp://' + selected.address + ':' + port + '/announce' : null;
    } finally {
      clearTimeout(timer);
    }
  }));
  return results.flatMap(r => r.status === 'fulfilled' && r.value ? [r.value] : []);
}

export async function startCompanion({
  port = 0, token, trackers = [], managed = false,
} = {}) {
  token ??= randomBytes(24).toString('base64url');
  if (!/^[A-Za-z0-9_-]{24,96}$/.test(token) || trackers.length > 8 ||
      trackers.some((value) => !['https:', 'http:', 'udp:'].includes(new URL(value).protocol))) {
    throw new Error('Invalid companion configuration.');
  }
  const WebTorrent = await loadWebTorrent(managed);
  const directory = await mkdtemp(join(tmpdir(), 'mirushin-torrent-'));
  const client = new WebTorrent({
    dht: false, lsd: false,
    tracker: managed ? { wrtc: false } : trackers.length > 0,
    natUpnp: false, natPmp: false, webSeeds: false, utPex: false, maxConns: 20,
    ...(managed ? {
      blocklist: PRIVATE_PEERS,
      utp: false,
      seedOutgoingConnections: false,
      uploadLimit: 128 * 1024,
    } : {}),
  });
  client.on('error', () => {});
  await once(client, 'ready');
  const entries = new Map();
  let resolvedTrackers;

  function discard(hash, entry) {
    if (entries.get(hash) !== entry) return;
    entries.delete(hash);
    client.remove(entry.torrent, { destroyStore: true }).catch(() => {});
  }

  async function torrentEntry(hash) {
    if (entries.has(hash)) {
      const existing = entries.get(hash);
      if (!existing.torrent.destroyed) return existing;
      entries.delete(hash);
    }
    if (managed) {
      resolvedTrackers ??= bundledTrackers(client).catch(() => []);
      trackers = await resolvedTrackers;
      if (trackers.length === 0) {
        resolvedTrackers = undefined;
        throw playbackError('trackers');
      }
    }
    if (entries.has(hash)) return entries.get(hash);
    if (entries.size >= LIMIT) {
      const victim = idleCandidate(entries, Date.now());
      if (!victim) throw playbackError('busy');
      discard(...victim);
    }
    const torrent = client.add(hash, {
      announce: trackers, path: directory, addUID: true, private: true, deselect: true,
      ...(managed ? { store: PlaybackStore, storeCacheSlots: 0 } : {}),
      // Never enable WebTorrent's file-mtime resume path.
      fileModtimes: null,
    });
    torrent.on('error', () => {});
    const entry = { torrent, pending: true, readers: 0, lastUsed: Date.now() };
    entry.ready = waitForMetadata(torrent, managed).then(() => {
      entry.pending = false;
    });
    // An unsuccessful lookup must not poison a later explicit Retry.
    entry.ready.catch(() => {
      if (entries.get(hash) !== entry) return;
      resolvedTrackers = undefined;
      discard(hash, entry);
    });
    entries.set(hash, entry);
    return entry;
  }

  const expire = setInterval(() => {
    for (const [hash, entry] of entries) {
      if (entry.readers || Date.now() - entry.lastUsed <= IDLE) continue;
      discard(hash, entry);
    }
  }, 15_000).unref();

  const server = createServer(async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    if (req.headers.host !== HOST + ':' + server.address().port || req.headers.origin ||
        !['HEAD', 'GET'].includes(req.method)) {
      res.writeHead(404).end();
      return;
    }
    const pattern = new RegExp('^/' + token + '/([a-f0-9]{40})/(largest|[0-9]{1,5})\\.(mp4|media)$');
    const status = req.url.endsWith('/status');
    const match = pattern.exec(status ? req.url.slice(0, -7) : req.url);
    if (!match) {
      res.writeHead(404).end();
      return;
    }
    const [, hash, index, route] = match;
    if (status) {
      // Authenticated, read-only observation. Do not create or keep a
      // torrent alive, follow arbitrary URLs, or expose swarm identities.
      const entry = entries.get(hash);
      if (req.method !== 'GET' || !entry) {
        res.writeHead(404).end();
        return;
      }
      const { torrent, pending } = entry;
      res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify({
        peers: torrent.numPeers,
        bytesPerSecond: Math.round(torrent.downloadSpeed),
        metadata: Boolean(torrent.metadata) || !pending,
        ready: !pending,
        ...(!pending && managed
          ? rangeProgress(torrent, selectVideo(torrent.files, index, route), 0, 4095)
          : {}),
      }));
      return;
    }
    let entry;
    let released = false;
    function release() {
      if (released || !entry) return;
      released = true;
      entry.lastUsed = Date.now();
      entry.readers--;
      if (entry.pending && !entry.readers) {
        resolvedTrackers = undefined;
        discard(hash, entry);
      }
    }
    try {
      entry = await torrentEntry(hash);
      if (managed && entry.readers >= MAX_READERS) {
        entry = null;
        throw playbackError('busy');
      }
      entry.readers++;
      res.once('close', release);
      if (res.destroyed) return;
      await entry.ready;
      if (res.destroyed) return;
      const file = selectVideo(entry.torrent.files, index, route);
      if (!file || !Number.isSafeInteger(file.length) || file.length <= 0) {
        res.writeHead(404).end();
        return;
      }
      const range = resolveRange(req.headers.range, file.length);
      if (!range) {
        res.writeHead(416, {'Content-Range': 'bytes */' + file.length}).end();
        return;
      }
      const { start, end } = range;
      const headers = {
        'Content-Type': videoType(file),
        'Content-Length': end - start + 1,
        'Accept-Ranges': 'bytes',
      };
      if (req.headers.range) headers['Content-Range'] = `bytes ${start}-${end}/${file.length}`;
      res.writeHead(req.headers.range ? 206 : 200, headers);
      if (req.method === 'HEAD') {
        res.end();
        return;
      }
      await new Promise((resolve) => {
        const controller = new AbortController();
        const abort = () => controller.abort();
        const stream = managed
          ? Readable.from(playbackRange(entry.torrent, file, start, end, controller.signal))
          : file.createReadStream({ start, end });
        entry.torrent.once('close', abort);
        // WebTorrent delivers a piece only after hash verification. A slow
        // partial piece can make progress without emitting a stream chunk.
        let cursor = start;
        const guard = new RangeGuard(performance.now());
        const timer = setInterval(() => {
          const progress = managed && cursor <= end
            ? rangeProgress(entry.torrent, file, cursor, Math.min(end, cursor + 4095))
            : {};
          if (guard.expired(performance.now(), progress.rangeBytes)) {
            stream.destroy();
            res.destroy();
          }
        }, 1000);
        stream.on('data', chunk => {
          cursor += chunk.length;
          guard.delivered(performance.now());
        });
        stream.on('error', () => res.destroy());
        res.once('close', () => {
          clearInterval(timer);
          entry.torrent.off('close', abort);
          abort();
          stream.destroy();
          resolve();
        });
        stream.pipe(res);
      });
    } catch (error) {
      if (res.destroyed) return;
      if (res.headersSent) res.destroy();
      else {
        const reason = ['no-peers', 'metadata-timeout', 'trackers', 'busy',
          'metadata-invalid', 'metadata-limit'].includes(error?.reason)
          ? error.reason : 'engine';
        res.writeHead(503, { 'X-MiruShin-Failure': reason }).end();
      }
    } finally {
      res.off('close', release);
      release();
    }
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, HOST, resolve);
  });
  return {
    base: `http://${HOST}:${server.address().port}/${token}/`,
    async close() {
      clearInterval(expire);
      server.closeAllConnections();
      await new Promise(resolve => server.close(resolve));
      await new Promise(resolve => client.destroy(resolve));
      await rm(directory, { recursive: true, force: true });
    },
  };
}

// Only measure pieces overlapping the requested bytes. A 4 KiB read can
// straddle two pieces, including at a non-aligned file boundary. The counters
// are advisory only. Only the WebTorrent verified stream can serve bytes.
export function rangeProgress(torrent, file, start, end) {
  const size = torrent.pieceLength;
  if (!file || !Number.isSafeInteger(size) || size <= 0 || torrent.destroyed ||
      !Number.isSafeInteger(file.offset) || start < 0 || start >= file.length ||
      end < start || end - start >= 4096) return {};
  const first = Math.floor((file.offset + start) / size);
  const last = Math.floor((file.offset + Math.min(end, file.length - 1)) / size);
  if (last - first > 1) return {};
  let rangeSize = 0;
  let rangeBytes = 0;
  for (let i = first; i <= last; i++) {
    const length = Math.min(size, torrent.length - i * size);
    if (!Number.isSafeInteger(length) || length <= 0) return {};
    const missing = torrent.bitfield?.get(i) ? 0 : torrent.pieces?.[i]?.missing;
    if (!Number.isSafeInteger(missing) || missing < 0 || missing > length) return {};
    rangeSize += length;
    rangeBytes += length - missing;
  }
  return { rangeBytes, rangeSize };
}

export class RangeGuard {
  constructor(now) { this.delivered(now); }
  delivered(now) {
    this.start = this.last = now;
    this.high = 0;
  }
  expired(now, received) {
    if (received > this.high) {
      this.high = received;
      this.last = now;
    }
    // Even corrupted or continually retried blocks cannot renew forever.
    return now - this.last >= 25_000 || now - this.start >= 120_000;
  }
}

// Narrow file candidates only. The protected native gateway validates the
// bytes and the decoder determines codec compatibility.
export function videoType(file) {
  const ext = /\.(mp4|m4v|mkv|webm)$/i.exec(file.name)?.[1].toLowerCase();
  return ({ mp4: 'video/mp4', m4v: 'video/mp4', mkv: 'video/x-matroska',
    webm: 'video/webm' })[ext];
}

export function selectVideo(files, index, route) {
  const matches = file => file && (route === 'mp4'
    ? /\.mp4$/i.test(file.name) : Boolean(videoType(file)));
  if (index !== 'largest') {
    const file = files[Number(index)];
    return matches(file) ? file : null;
  }
  return files.reduce((best, file) => matches(file) &&
    (!best || file.length > best.length) ? file : best, null);
}

function resolveRange(range, length) {
  if (range == null) return { start: 0, end: length - 1 };
  const match = /^bytes=(\d*)-(\d*)$/.exec(range);
  if (!match || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, length - Number(match[2]));
  const end = !match[1] || !match[2] ? length - 1 : Math.min(length - 1, Number(match[2]));
  return Number.isSafeInteger(start) && Number.isSafeInteger(end) && start <= end
    ? { start, end } : null;
}

function waitForMetadata(torrent, managed) {
  return new Promise((resolve, reject) => {
    let connected = false;
    const peer = () => { connected = true; };
    torrent.on('wire', peer);
    const timer = setTimeout(() => {
      finish(playbackError(connected ? 'metadata-timeout' : 'no-peers'));
    }, 12_000);
    const ready = () => finish();
    const failed = () => finish(playbackError('metadata-invalid'));
    const metadata = () => {
      const { length, pieceLength, pieces, files } = torrent;
      if (!Number.isSafeInteger(length) || length <= 0 ||
          !Number.isSafeInteger(pieceLength) || pieceLength <= 0 ||
          Math.ceil(length / pieceLength) !== pieces.length) {
        finish(playbackError('metadata-invalid'));
      } else if (pieceLength > 32 * MiB || pieces.length > 262144 || files.length > 8192) {
        finish(playbackError('metadata-limit'));
      }
    };
    function finish(error) {
      clearTimeout(timer);
      torrent.off('wire', peer);
      torrent.off('metadata', metadata);
      torrent.off('close', failed);
      torrent.off('ready', ready);
      torrent.off('error', failed);
      if (error) reject(error);
      else resolve();
    }
    if (managed) torrent.once('metadata', metadata);
    torrent.once('close', failed);
    torrent.once('ready', ready);
    torrent.once('error', failed);
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  const managed = process.argv[2] === '--managed';
  const trackers = managed ? [] :
    (process.env.MIRUSHIN_TORRENT_TRACKERS || '').split(',').filter(Boolean);
  const companion = await startCompanion({
    managed,
    trackers,
    port: managed ? 0 : Number(process.env.MIRUSHIN_TORRENT_PORT || 0),
  });
  if (!managed) console.log('Paste this local access URL into MiruShin. Keep it private.');
  console.log(companion.base);
  let closing;
  const shutdown = () => {
    closing ??= companion.close().finally(() => process.stdin.pause());
  };
  if (managed) {
    process.stdin.once('end', shutdown);
    process.stdin.resume();
  }
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.once(signal, shutdown);
  }
}
