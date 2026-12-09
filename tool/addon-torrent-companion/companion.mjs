import { randomBytes } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import WebTorrent from 'webtorrent';

const HOST = '127.0.0.1';
const LIMIT = 4;
const IDLE = 120_000;

export async function startCompanion({ port = 0, token, trackers = [] } = {}) {
  token ??= randomBytes(24).toString('base64url');
  if (!/^[A-Za-z0-9_-]{24,96}$/.test(token) || trackers.length > 8 ||
      trackers.some((value) => !['https:', 'http:', 'udp:'].includes(new URL(value).protocol))) {
    throw new Error('Invalid companion configuration.');
  }
  const directory = await mkdtemp(join(tmpdir(), 'mirushin-torrent-'));
  const client = new WebTorrent({
    dht: false, lsd: false, tracker: trackers.length > 0,
    natUpnp: false, natPmp: false, webSeeds: false, utPex: false, maxConns: 20,
  });
  client.on('error', () => {});
  const entries = new Map();

  function torrentEntry(hash) {
    if (entries.has(hash)) return entries.get(hash);
    if (entries.size >= LIMIT) return null;
    const torrent = client.add(hash, {
      announce: trackers, path: directory, addUID: true, private: true, deselect: true,
    });
    torrent.on('error', () => {});
    const ready = waitForMetadata(torrent);
    ready.catch(() => {});
    const entry = { torrent, ready, readers: 0, lastUsed: Date.now() };
    entries.set(hash, entry);
    return entry;
  }

  const expire = setInterval(() => {
    for (const [hash, entry] of entries) {
      if (entry.readers || Date.now() - entry.lastUsed <= IDLE) continue;
      entries.delete(hash);
      client.remove(hash, { destroyStore: true }).catch(() => {});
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
    const pattern = new RegExp('^/' + token + '/([a-f0-9]{40})/(largest|[0-9]{1,5})\\.mp4$');
    const match = pattern.exec(req.url);
    if (!match) {
      res.writeHead(404).end();
      return;
    }
    const [, hash, index] = match;
    let entry;
    try {
      entry = torrentEntry(hash);
      if (!entry) {
        res.writeHead(503).end();
        return;
      }
      entry.readers++;
      await entry.ready;
      if (res.destroyed) return;
      const file = index === 'largest'
        ? entry.torrent.files.filter(isMp4).reduce((largest, current) =>
            !largest || current.length > largest.length ? current : largest, null)
        : entry.torrent.files[Number(index)];
      if (!file || !isMp4(file) || file.length <= 0) {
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
        'Content-Type': 'video/mp4',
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
        const stream = file.createReadStream({ start, end });
        const timer = setTimeout(() => { stream.destroy(); res.destroy(); }, 25_000);
        stream.on('data', () => timer.refresh());
        stream.on('error', () => res.destroy());
        res.once('close', () => {
          clearTimeout(timer);
          stream.destroy();
          resolve();
        });
        stream.pipe(res);
      });
    } catch {
      if (res.headersSent) res.destroy();
      else res.writeHead(503).end();
    } finally {
      if (entry) {
        entry.lastUsed = Date.now();
        entry.readers--;
      }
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

function isMp4(file) {
  return /\.mp4$/i.test(file.name);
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

function waitForMetadata(torrent) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => finish(new Error('Metadata timed out')), 12_000);
    const ready = () => finish();
    const failed = () => finish(new Error('Torrent unavailable'));
    function finish(error) {
      clearTimeout(timer);
      torrent.off('ready', ready);
      torrent.off('error', failed);
      if (error) reject(error);
      else resolve();
    }
    torrent.once('ready', ready);
    torrent.once('error', failed);
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const trackers = (process.env.MIRUSHIN_TORRENT_TRACKERS || '').split(',').filter(Boolean);
  const companion = await startCompanion({ trackers, port: Number(process.env.MIRUSHIN_TORRENT_PORT || 0) });
  console.log('Paste this local access URL into MiruShin. Keep it private.');
  console.log(companion.base);
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.once(signal, async () => { await companion.close(); });
  }
}
